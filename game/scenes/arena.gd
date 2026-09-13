class_name Arena
extends Node2D

## Squares on a board. Spawning goes through MultiplayerSpawner so a client's
## copy is built by the same replication path a floor's contents will use.

## Fires once, when nothing hostile is left standing (D-SOCIAL).
signal floor_clear

const PLAYER_SCENE := "res://scenes/player_actor.tscn"
const ENEMY_SCENE := "res://scenes/enemy_square.tscn"
const NPC_SCENE := "res://scenes/npc_square.tscn"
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
## How long a death is held before the warp home (D-DEATH). Long enough to read
## as an ending rather than a stumble.
const DEATH_DELAY_MS := 1500
## How long a fallen enemy or NPC remains in the room while fading.
const NPC_DEATH_FADE_MS := 400
## Granted to every player standing when a floor is called clear. Floor 0
## therefore pays nothing, which is the literal consequence of the rule.
const CURRENCY_PER_FLOOR := 10
## A conversation is a close-range interaction, not a remote command. The
## edge-to-edge check lives on the authority beside every other action gate.
const CONVERSATION_RANGE_PX := 160.0
const MAX_CONVERSATION_MESSAGE_LENGTH := 500
const GAME_OVER_NO_SACRIFICE := "There is nothing left to sacrifice."

## The placeholder ground: 40x24 tiles centred on the origin, which is also
## where `spawn_player` leaves a body. B3's real floors (D-FLOOR) replace the
## drawn rectangle entirely; these constants exist so distances in the arena
## are expressed in tiles rather than round pixel numbers, and they back the
## `FloorFill`/`FloorBorder` offsets in `arena.tscn` by hand — the same
## convention `Body`'s 24x24 offsets already follow in the actor scenes.
const TILE_PX := 32.0
## An entry room can carry neutral social spawns. Keep those bodies one tile off
## the arrival point so the player's first physics tick does not resolve an
## overlap and look like unsolicited movement.
const ENTRY_SPAWN_OFFSETS := [
	Vector2(0.0, TILE_PX),
	Vector2(-TILE_PX, TILE_PX),
	Vector2(TILE_PX, TILE_PX),
	Vector2(0.0, TILE_PX * 2.0),
	Vector2(-TILE_PX * 2.0, TILE_PX),
	Vector2(TILE_PX * 2.0, TILE_PX),
	Vector2(-TILE_PX, TILE_PX * 2.0),
	Vector2(TILE_PX, TILE_PX * 2.0),
]
## Half-extents keep the border (one tile wider on each side, see `arena.tscn`)
## inside the 1152x648 viewport's visible half-extents at the camera's fixed
## zoom of 1.0 (576px / 324px) — 640/384 put the border off-screen entirely.
const FLOOR_HALF_WIDTH_PX := 480.0
const FLOOR_HALF_HEIGHT_PX := 256.0

## B3 wires real floors; every B1 Event reports the ground floor.
@export var floor_index := 0

## Wall-clock deadline for the warp home, the same convention `HitStop.until_ms`
## uses and public for the same reason: a suite back-dates it rather than waiting
## out a real 1.5s, since what is under test is `now >= deadline`.
var death_deadline_ms := 0

var _floor_cleared := false
var _floor_loaded := false
var _floor_error := ""
## Where each player is going once the floor they asked for has actually been
## built — the seam that makes a cross-floor warp one motion. An array rather
## than one slot: two players can die together on a floor deeper than their
## shared checkpoint (see `_dying_players`), and each needs its own entry in
## flight, or the second `warp_to()` call would overwrite the first's before
## either floor load resolves.
var _pending_respawn: Array[Dictionary] = []
var _death_armed := false
var _rebirth_waiting := false
## Event choices are opened by the server and answered by the owning peer. The
## copied document is the server's pending question; never trust an event or
## choice sent back by a client to identify what it was shown.
var _pending_run_events: Dictionary = {}
var _pending_conversations: Dictionary = {}
var _conversation_sequence := 0
## Everyone waiting out the delay. A list rather than one body: two players can
## fall in the same fight, and the second one arriving must not leave the first
## lying there forever. They share one deadline, which a later death pushes out —
## the same "extend, never shorten" rule `HitStop.trigger` applies.
var _dying_players: Array[PlayerActor] = []
var _dying_non_players: Array[Actor] = []

@onready var actors: Node2D = $Actors
@onready var spawner: MultiplayerSpawner = $ActorSpawner
@onready var floor_loader: FloorLoader = $FloorLoader
@onready var decay_client: DecayClient = $DecayClient
@onready var floor_state: FloorState = $FloorState
@onready var corpse_ledger: CorpseLedger = $CorpseLedger
@onready var run_state: RunState = $RunState
@onready var turn_controller: TurnBasedCombat = $TurnBasedCombat
@onready var conversation_client: ConversationClient = $ConversationClient


## The `Arena` a node somewhere under a floor belongs to. A parent walk rather
## than a group or an autoload, because that is how `VerbController` has always
## reached it and there is no registry to join.
static func containing(node: Node) -> Arena:
	var walk := node.get_parent()
	while walk != null:
		if walk is Arena:
			return walk as Arena
		walk = walk.get_parent()
	return null


## The floor a node is standing on, or 0 for any node outside an `Arena` —
## every bare unit fixture. The one fallback both `VerbController` and
## `PlayerActor` need, so it lives once rather than being copied at each
## call site.
static func floor_index_of(node: Node) -> int:
	var arena := containing(node)
	return 0 if arena == null else arena.floor_index


func _ready() -> void:
	floor_loader.floor_loaded.connect(build_floor)
	floor_loader.refresh_loaded.connect(apply_refresh)
	floor_loader.floor_load_failed.connect(_on_floor_load_failed)
	decay_client.debt_received.connect(_on_debt_received)
	conversation_client.conversation_completed.connect(_on_conversation_completed)
	OracleLink.refresh_requested.connect(_on_refresh_requested)
	floor_clear.connect(_on_floor_clear)
	## A plain `add_child` under `_spawnable_scenes` replicates the node but not
	## a per-instance authority change — Godot only picks that up when the
	## authority is set inside the spawner's own `spawn_function` callback, at
	## the point it calls `add_child` itself; setting it any other time leaves
	## the spawned MultiplayerSynchronizer stuck with no network ID on the
	## client. Player spawning routes through `spawner.spawn()` for exactly
	## this reason; enemies keep the plain path since they never need
	## authority off the server default.
	spawner.spawn_function = _spawn_player_node


## The floor's own state is the authority's to decide, the same as any verb's
## outcome (D-AUTH) — a client that decided its own floor was clear would be
## announcing an ending the server had not reached.
func _physics_process(_delta: float) -> void:
	if is_multiplayer_authority():
		evaluate_floor_clear()
		# Polled against a deadline rather than awaited on a `Timer`, the same shape
		# `HitStop` uses: a per-frame comparison is already exact, and it is the only
		# version a suite can test by back-dating the deadline.
		if _death_armed and Time.get_ticks_msec() >= death_deadline_ms:
			if decay_client.is_configured():
				respawn_after_death()
			else:
				_open_rebirth_choices()
	# The authority decides when a body dies, but each peer owns its own drawing
	# clock and therefore its own visual cleanup. A replicated hp drop is enough
	# for a client to discover the corpse; it must not wait for the authority's
	# despawn packet or the fade would be a server-side timing accident.
	_sweep_finished_fades()


## "Every hostile dead or non-hostile" (D-SOCIAL) — which is what makes the
## thirteen verbs beatable without a strike: a square talked round stops
## counting just as surely as one killed. Public and delta-free so a suite can
## decide when the check runs, the same split `EnemySquare.tick()` uses.
func evaluate_floor_clear() -> bool:
	if not _floor_loaded:
		return false
	if _run_has_game_over_player():
		return false
	if _floor_cleared:
		return true
	for child in actors.get_children():
		if child is Actor and _is_standing_hostile(child as Actor):
			return false
	_floor_cleared = true
	floor_clear.emit()
	return true


func _run_has_game_over_player() -> bool:
	for child in actors.get_children():
		if child is PlayerActor and (child as PlayerActor).is_game_over:
			return true
	return false


## Whether the floor has already been called clear. `evaluate_floor_clear()`
## flips a private one-shot; `Stairs` needs to read it after the fact rather
## than re-run the sweep, which would fire the signal a second time.
func is_floor_cleared() -> bool:
	return _floor_cleared


func is_floor_loaded() -> bool:
	return _floor_loaded


## The reason the last floor load failed, or empty. Also on screen — see
## `_on_floor_load_failed` — but returned here so a suite asserts the same
## string the player reads.
func last_floor_error() -> String:
	return _floor_error


## Builds one floor document into the world: geometry, spawns, boss, and the two
## trigger areas. The whole of it hangs off a single root node, so the next
## descent tears the old floor down in one move rather than leaving a stale
## stairwell behind.
func build_floor(doc: Dictionary) -> void:
	_floor_error = ""
	_set_error_label("")
	_floor_loaded = false
	turn_controller._end_battle()
	floor_index = int(doc["floor"])
	_floor_cleared = false
	_cancel_pending_conversations()
	_cancel_pending_run_events()
	_retire_current_floor()

	var built := FloorBuilder.build(doc)
	var floor_root: Node2D = built["root"]
	floor_state.floor_root = floor_root
	add_child(floor_root)
	# `add_child` appends, which would put the whole floor after `Actors` in the
	# child list and so draw its room and corridor fills over every body on it —
	# the player and the hollows are invisible until they walk into a gap. Slotted
	# immediately ahead of `Actors` rather than at index 0: the real floor is
	# meant to cover `FloorFill`/`FloorBorder`, the placeholder ground it
	# replaces (D-FLOOR), and index 0 would bury it under them instead.
	move_child(floor_root, actors.get_index())
	var centers: Dictionary = built["room_centers"]
	floor_state.floor_doc = doc
	floor_state.room_centers = centers
	floor_state.room_rects = built["room_rects"]
	floor_state.floor_rect = built["floor_rect"]
	run_state.on_floor_built(floor_index)
	# Send the authoritative document before the server dispatches its replicated
	# floor actors. A joining client can build the geometry first, then receive
	# the same enemy/NPC spawn packets in order rather than briefly moving on the
	# placeholder or deleting a spawn that arrived ahead of the document.
	_sync_floor_to_all_peers()

	_dispatch_spawns(doc, centers)
	var boss: Dictionary = doc["boss"]
	var boss_room := String(boss["room"])
	_spawn_boss(_spawn_position_for_room(boss_room, centers.get(boss_room, Vector2.ZERO)), boss)
	_place_triggers(doc, centers)
	_place_events(doc, centers)
	corpse_ledger.mount_all(floor_root, floor_index)
	# Every build places every player at the entry room first, then a pending
	# respawn overrides the one player it names. That single application point is
	# what makes descent, a warp-menu selection and a death home all one motion:
	# a body left at the old floor's coordinates would otherwise land wherever the
	# new floor happened to build there — inside a wall, or off the map entirely.
	for child in actors.get_children():
		if child is PlayerActor:
			floor_state.place_at_entry(child as PlayerActor)
	_apply_pending_respawn()
	_floor_loaded = true
	if not multiplayer.has_multiplayer_peer() or is_multiplayer_authority():
		floor_loader.notify_entered(floor_index)
	if not multiplayer.has_multiplayer_peer() or is_multiplayer_authority():
		_sync_run_state_to_all_players()


## The floor document is authoritative world state, not a client-side oracle
## request. Send it before the matching MultiplayerSpawner packets so a remote
## player gets collision geometry and room framing before it is allowed to move.
func sync_floor_to_peer(peer_id: int) -> void:
	if (
		not multiplayer.has_multiplayer_peer()
		or not is_multiplayer_authority()
		or peer_id <= 0
		or peer_id == multiplayer.get_unique_id()
		or floor_state.floor_doc.is_empty()
	):
		return
	_receive_floor_document.rpc_id(
		peer_id, peer_id, floor_state.floor_doc.duplicate(true)
	)


func _sync_floor_to_all_peers() -> void:
	if not multiplayer.has_multiplayer_peer() or not is_multiplayer_authority():
		return
	for peer_id in multiplayer.get_peers():
		sync_floor_to_peer(int(peer_id))


@rpc("authority", "call_remote", "reliable")
func _receive_floor_document(target_peer_id: int, doc: Dictionary) -> void:
	if is_multiplayer_authority() or target_peer_id != multiplayer.get_unique_id():
		return
	if _floor_loaded and floor_state.floor_doc == doc:
		return
	var errors := ContractLoader.validate("floor", doc)
	if not errors.is_empty():
		push_error("net: server sent an invalid floor document: %s" % str(errors))
		return
	build_floor(doc)


## Hostiles become `EnemySquare`s and everything else an `NPCSquare`; `count` is
## per entry, not per floor, so a document that asks for two bodies gets two.
## Non-entry bodies stand in a row centred on their room a tile apart. Entry
## bodies use the safe candidate row below so they cannot overlap the arriving
## player; both rules are fixed, so peers agree without exchanging positions.
func _dispatch_spawns(doc: Dictionary, centers: Dictionary) -> void:
	var personas := _personas_by_id(doc)
	var rumor_pool := _rumors_by_id(doc)
	var spawns: Array = doc["spawns"]
	var entry_room_id := _entry_room_id(doc)
	for entry in spawns.size():
		var spawn: Dictionary = spawns[entry]
		var room_id := String(spawn["room"])
		var center: Vector2 = centers.get(room_id, Vector2.ZERO)
		var count := int(spawn["count"])
		for index in count:
			var offset := (index - (count - 1) / 2.0) * TILE_PX
			var at := center + Vector2(offset, 0.0)
			if room_id == entry_room_id:
				at = _spawn_position_for_room(room_id, center)
			var hostile := String(spawn["actor_kind"]) == HOSTILE_ACTOR_KIND
			var full_id := _spawn_actor_id(spawn, room_id, entry, index, hostile)
			# What was killed here stays killed. The floor document is the same
			# on every descent, so without this the walk back down would be the
			# same fight again.
			if floor_state.is_spawn_dead(floor_index, full_id):
				continue
			if hostile:
				spawn_enemy(at, int(spawn["telegraph_tier"]), full_id)
				continue
			_spawn_npc(at, personas.get(spawn["persona_id"], {}), full_id, rumor_pool)


## `boss.room` and the document's own top-level `checkpoint` field are both
## required, so both triggers always have a room to stand in. Added under the
## floor's root rather than the arena, so they are torn down with the geometry
## they belong to.
func _place_triggers(doc: Dictionary, centers: Dictionary) -> void:
	var stairs := Stairs.new()
	stairs.name = "Stairs"
	stairs.position = centers.get(doc["boss"]["room"], Vector2.ZERO)
	floor_state.floor_root.add_child(stairs)

	var checkpoint_room := String(doc["checkpoint"])
	var checkpoint := Checkpoint.new()
	checkpoint.name = "Checkpoint"
	checkpoint.room_id = checkpoint_room
	checkpoint.position = centers.get(checkpoint_room, Vector2.ZERO)
	floor_state.floor_root.add_child(checkpoint)


func _place_events(doc: Dictionary, centers: Dictionary) -> void:
	for event: Dictionary in doc.get("events", []):
		var event_id := String(event.get("id", ""))
		var room_id := String(event.get("room", ""))
		var position: Vector2 = centers.get(room_id, Vector2.ZERO)
		if String(event.get("kind", "")) == "miniboss":
			_spawn_miniboss(position, event)
		var trigger := RunEventTrigger.new()
		trigger.name = "Event:%s" % event_id.replace(":", "-")
		trigger.position = position
		trigger.configure(event)
		floor_state.floor_root.add_child(trigger)


func _spawn_miniboss(at: Vector2, event: Dictionary) -> Actor:
	var event_id := String(event.get("id", ""))
	var actor_id := "enemy:miniboss:%s" % event_id
	if floor_state.is_spawn_dead(floor_index, actor_id):
		return null
	var enemy := spawn_enemy(at + Vector2(52.0, 0.0), mini(floor_index / 3 + 1, 6), actor_id)
	if enemy == null:
		return null
	enemy.hp_max = 80.0 + floor_index * 20.0
	enemy.hp = enemy.hp_max
	enemy.will_max = 60.0 + floor_index * 10.0
	enemy.will = enemy.will_max
	(enemy as EnemySquare).resize_body(30.0)
	return enemy


func activate_run_event(event: Dictionary, player: PlayerActor) -> bool:
	if (
		not is_multiplayer_authority()
		or player == null
		or player.is_dead
		or player.is_game_over
		or not run_state.is_active()
	):
		return false
	var event_id := String(event.get("id", ""))
	if event_id.is_empty() or run_state.is_event_claimed(event_id):
		return false
	var event_room := String(event.get("room", ""))
	if _event_room_has_hostile(event_room):
		return false
	var peer_id := player.owner_peer_id
	var choices := run_state.event_choices(event)
	_pending_run_events[peer_id] = {
		"event": event.duplicate(true),
		"event_id": event_id,
	}
	if peer_id == multiplayer.get_unique_id():
		var screen := player.screens.run_event_screen()
		if screen == null:
			_pending_run_events.erase(peer_id)
			return false
		screen.open_event(event, choices, player)
	else:
		if not run_state._peer_is_connected(peer_id):
			_pending_run_events.erase(peer_id)
			return false
		run_state._present_run_event.rpc_id(
			peer_id, peer_id, event.duplicate(true), choices, run_state.snapshot()
		)
	return true


func complete_run_event(event: Dictionary, choice_id: String, player: PlayerActor) -> bool:
	if not is_multiplayer_authority() or player == null:
		return false
	var pending: Variant = _pending_run_events.get(player.owner_peer_id)
	if not pending is Dictionary:
		return false
	var pending_event: Variant = (pending as Dictionary).get("event", {})
	var event_id := String(event.get("id", ""))
	if (
		event_id.is_empty()
		or String((pending as Dictionary).get("event_id", "")) != event_id
		or not pending_event is Dictionary
	):
		return false
	var accepted: bool = run_state.choose_event_option(
		pending_event as Dictionary, choice_id, player
	)
	if accepted:
		_pending_run_events.erase(player.owner_peer_id)
		run_state._refresh_build(player)
		_sync_run_state_to_all_players()
	return accepted


## Start one model-backed turn after the authority has checked the body, target,
## range and message. The client request id is only a correlation token for the
## owning screen; it never identifies the player or target on the server.
func begin_conversation(
	player: PlayerActor, npc: NPCSquare, message: String, client_request_id: String = ""
) -> bool:
	if not is_multiplayer_authority() or player == null:
		return false
	var peer_id := player.owner_peer_id
	if npc == null:
		_deliver_conversation_result(
			peer_id, client_request_id, "", "", {}, "that conversation target is no longer here"
		)
		return false
	var clean_message := message.strip_edges()
	var failure := ""
	if (
		player.get_parent() != actors
		or npc.get_parent() != actors
		or player.is_dead
		or player.is_game_over
	):
		failure = "that conversation target is no longer here"
	elif not npc.is_targetable() or npc.persona_id.is_empty():
		failure = "that NPC has nothing to say"
	elif player.edge_distance_to(npc) > CONVERSATION_RANGE_PX:
		failure = "move closer to the NPC before speaking"
	elif clean_message.is_empty() or clean_message.length() > MAX_CONVERSATION_MESSAGE_LENGTH:
		failure = "your message must contain 1-%d characters" % MAX_CONVERSATION_MESSAGE_LENGTH
	elif _conversation_pending_for_peer(peer_id):
		failure = "the NPC is still considering your last question"
	elif not conversation_client.is_configured():
		failure = "conversation needs a live Oracle"
	if not failure.is_empty():
		_deliver_conversation_result(
			peer_id,
			client_request_id,
			npc.actor_id,
			npc.persona_id,
			{},
			failure
		)
		return false

	_conversation_sequence += 1
	var request_id := "conversation:%d" % _conversation_sequence
	_pending_conversations[request_id] = {
		"peer_id": peer_id,
		"client_request_id": client_request_id,
		"player_actor_id": player.actor_id,
		"npc_actor_id": npc.actor_id,
		"persona_id": npc.persona_id,
		"persona_name": npc.persona_name,
	}
	var payload := {
		"actor": player.actor_id,
		"floor": floor_index,
		"persona_id": npc.persona_id,
		"message": clean_message,
	}
	if conversation_client.request(request_id, payload):
		return true
	if not _pending_conversations.has(request_id):
		# ConversationClient can emit a synchronous transport failure after its
		# HTTPRequest rejects the request immediately. Its callback already
		# delivered that reason, so do not send a second result below.
		return false
	_pending_conversations.erase(request_id)
	_deliver_conversation_result(
		peer_id,
		client_request_id,
		npc.actor_id,
		npc.persona_id,
		{},
		"could not start the conversation request"
	)
	return false


## A remote player never gets to choose which player body the HTTP request uses.
## The sender owns exactly one body, and the target is resolved from this
## server's actor tree before `begin_conversation` sees it.
@rpc("any_peer", "call_remote", "reliable")
func request_conversation(
	player_actor_id: String, npc_actor_id: String, message: String, client_request_id: String
) -> void:
	if not is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id <= 0:
		return
	var player := actor_for_peer(sender_id)
	if player == null or player.actor_id != player_actor_id:
		return
	var npc := actor_for_id(npc_actor_id) as NPCSquare
	begin_conversation(player, npc, message, client_request_id)


func _on_conversation_completed(request_id: String, document: Dictionary, reason: String) -> void:
	var pending: Variant = _pending_conversations.get(request_id)
	if not pending is Dictionary:
		return
	_pending_conversations.erase(request_id)
	var entry := pending as Dictionary
	_deliver_conversation_result(
		int(entry["peer_id"]),
		String(entry.get("client_request_id", "")),
		String(entry["npc_actor_id"]),
		String(entry.get("persona_id", "")),
		document,
		reason
	)


func _deliver_conversation_result(
	peer_id: int,
	client_request_id: String,
	npc_actor_id: String,
	persona_id: String,
	document: Dictionary,
	reason: String
) -> void:
	var player := actor_for_peer(peer_id)
	if player == null:
		return
	var persona_name := String(document.get("persona_name", ""))
	if persona_name.is_empty():
		var npc := actor_for_id(npc_actor_id) as NPCSquare
		persona_name = "" if npc == null else npc.persona_name
	var response := String(document.get("response", ""))
	var history: Array = []
	var history_value: Variant = document.get("history", [])
	if history_value is Array:
		history = history_value
	if peer_id == multiplayer.get_unique_id():
		var screen := player.screens.conversation_screen()
		if screen != null:
			screen.receive_result(client_request_id, persona_id, persona_name, response, history, reason)
		return
	if not run_state._peer_is_connected(peer_id):
		return
	_receive_conversation_result.rpc_id(
		peer_id,
		peer_id,
		client_request_id,
		npc_actor_id,
		persona_id,
		persona_name,
		response,
		history,
		reason
	)


@rpc("authority", "call_remote", "reliable")
func _receive_conversation_result(
	target_peer_id: int,
	client_request_id: String,
	_npc_actor_id: String,
	persona_id: String,
	persona_name: String,
	response: String,
	history: Array,
	reason: String
) -> void:
	if is_multiplayer_authority() or target_peer_id != multiplayer.get_unique_id():
		return
	var player := actor_for_peer(target_peer_id)
	if player == null:
		return
	var screen := player.screens.conversation_screen()
	if screen != null:
		screen.receive_result(client_request_id, persona_id, persona_name, response, history, reason)


func _conversation_pending_for_peer(peer_id: int) -> bool:
	for pending: Variant in _pending_conversations.values():
		if pending is Dictionary and int((pending as Dictionary).get("peer_id", 0)) == peer_id:
			return true
	return false


func _cancel_pending_conversations() -> void:
	conversation_client.cancel_all()
	_pending_conversations.clear()
	for child in actors.get_children():
		if child is PlayerActor:
			var screen := (child as PlayerActor).screens.conversation_screen()
			if screen != null:
				screen.close()


func _cancel_conversations_for_peer(peer_id: int) -> void:
	var request_ids: Array[String] = []
	for request_id: String in _pending_conversations:
		var pending: Variant = _pending_conversations[request_id]
		if pending is Dictionary and int((pending as Dictionary).get("peer_id", 0)) == peer_id:
			request_ids.append(request_id)
	for request_id: String in request_ids:
		conversation_client.cancel(request_id)
		_pending_conversations.erase(request_id)
	var player := actor_for_peer(peer_id)
	if player != null:
		var screen := player.screens.conversation_screen()
		if screen != null:
			screen.close()


func _sync_run_state_to(player: PlayerActor) -> void:
	if player == null or not is_instance_valid(player):
		return
	var peer_id := player.owner_peer_id
	if peer_id == multiplayer.get_unique_id():
		run_state.apply_to_player(player)
		run_state._reconcile_level_up_screen(player)
		run_state._refresh_build(player)
		return
	if not run_state._peer_is_connected(peer_id):
		return
	run_state._receive_run_state.rpc_id(peer_id, peer_id, run_state.snapshot())


func _sync_run_state_to_all_players() -> void:
	for child in actors.get_children():
		if child is PlayerActor:
			_sync_run_state_to(child as PlayerActor)


func _event_room_has_hostile(room_id: String) -> bool:
	if not floor_state.room_rects.has(room_id):
		return false
	var rect: Rect2 = floor_state.room_rects.get(room_id, Rect2())
	for child in actors.get_children():
		if child is Actor and rect.has_point((child as Actor).global_position):
			if _is_standing_hostile(child as Actor):
				return true
	return false


func _cancel_pending_run_events() -> void:
	for peer_variant: Variant in _pending_run_events.keys():
		_cancel_run_event_for_peer(int(peer_variant))


func _cancel_run_event_for_peer(peer_id: int) -> void:
	var pending: Variant = _pending_run_events.get(peer_id)
	var event_id := ""
	if pending is Dictionary:
		event_id = String((pending as Dictionary).get("event_id", ""))
	_pending_run_events.erase(peer_id)
	if peer_id == multiplayer.get_unique_id():
		var local_player := actor_for_peer(peer_id)
		if local_player != null:
			var local_screen := local_player.screens.run_event_screen()
			if local_screen != null:
				local_screen.cancel_event(event_id)
		return
	if run_state._peer_is_connected(peer_id):
		run_state._cancel_run_event.rpc_id(peer_id, peer_id, event_id)


## Teleports one player to any checkpoint they have actually stood on, on this
## floor or another. A key for a floor that is not the one built dispatches a
## load and defers the placement to `build_floor`, which is the same optimistic
## return `Stairs.touch` already makes: true means the move was set in motion,
## not that the body has already arrived.
##
## The mover is named rather than swept for. `WarpMenu` only ever exists on the
## local player's own client, but this runs on the authority (D-AUTH, like every
## other floor-state mutator here), where every connected body is in reach — so
## a sweep over `Actors` would make one player's warp drag the whole session.
func warp_to(key: String, player: PlayerActor) -> bool:
	if not is_multiplayer_authority():
		return false
	if player == null or not floor_state.visited_checkpoints.has(key):
		return false
	var target_floor := floor_from_checkpoint_key(key)
	if target_floor < 0:
		return false
	if target_floor == floor_index:
		return _place_at_checkpoint(player, key)
	_pending_respawn = _pending_respawn.filter(
		func(entry: Dictionary) -> bool: return entry["player"] != player
	)
	_pending_respawn.append({"floor": target_floor, "key": key, "player": player})
	floor_loader.load_floor(target_floor)
	return true


## The floor half of a `FloorState.checkpoint_key`, or -1. Split on the first
## separator only: a room id carries colons of its own, so `"2:room:0"` is floor 2's
## `room:0` rather than three fields.
static func floor_from_checkpoint_key(key: String) -> int:
	var head := key.get_slice(":", 0)
	return head.to_int() if head.is_valid_int() else -1


func _place_at_checkpoint(player: PlayerActor, key: String) -> bool:
	if floor_state.floor_root == null:
		return false
	var checkpoint := floor_state.floor_root.get_node_or_null("Checkpoint") as Checkpoint
	if checkpoint == null or FloorState.checkpoint_key(floor_index, checkpoint.room_id) != key:
		return false
	player.global_position = checkpoint.global_position
	return true


func _apply_pending_respawn() -> void:
	var remaining: Array[Dictionary] = []
	for entry in _pending_respawn:
		if int(entry["floor"]) != floor_index:
			remaining.append(entry)
			continue
		var player: PlayerActor = entry["player"]
		if player == null or not is_instance_valid(player):
			continue
		# The entry-room placement above already ran, so a checkpoint that has
		# gone missing leaves the player somewhere legal rather than nowhere.
		_place_at_checkpoint(player, String(entry["key"]))
	_pending_respawn = remaining


## Death, from the killing blow to the body left behind (D-DEATH). Called by
## `Actor._on_death` for every body that falls, player or not: what a death means
## is the arena's, and the two meanings are different enough to branch here
## rather than to spread the arena's own state across two subtypes.
func handle_death(actor: Actor) -> void:
	if not is_multiplayer_authority() or actor == null:
		return
	if not actor is PlayerActor:
		_cancel_conversations_for_npc(actor.actor_id)
		run_state._record_hostile_defeat(actor, floor_index)
		floor_state.record_dead_spawn(floor_index, actor.actor_id)
		_report_persona_death(actor)
		if not actor.persona_text.is_empty():
			actor.death_words_stamp_at_ms = Time.get_ticks_msec()
		_dying_non_players.append(actor)
		return
	var player := actor as PlayerActor
	if player.is_dead or player.is_game_over:
		return
	var level_up_screen := player._level_up_screen()
	if level_up_screen != null:
		level_up_screen.close()
	_cancel_conversations_for_peer(player.owner_peer_id)
	_cancel_run_event_for_peer(player.owner_peer_id)
	player.is_dead = true
	corpse_ledger.drop_body(
		player.actor_id,
		player.carried_currency,
		floor_index,
		player.global_position,
		floor_state.floor_root
	)
	player.carried_currency = 0
	death_deadline_ms = maxi(death_deadline_ms, Time.get_ticks_msec() + DEATH_DELAY_MS)
	_death_armed = true
	_dying_players.append(player)
	decay_client.record_death(player.actor_id, floor_index)


## A live death with no legal sacrifice is terminal. The run belongs to the
## arena, so all player copies receive the same end state and no peer can keep
## advancing the shared floor after the debt has become impossible to settle.
func end_game(player: PlayerActor, reason := GAME_OVER_NO_SACRIFICE) -> void:
	if not is_multiplayer_authority() or player == null:
		return
	if player.is_game_over and not run_state.is_active():
		return
	_death_armed = false
	_rebirth_waiting = false
	death_deadline_ms = 0
	turn_controller._end_battle()
	_dying_players.clear()
	_cancel_pending_conversations()
	_cancel_pending_run_events()
	for child in actors.get_children():
		if not child is PlayerActor:
			continue
		var target := child as PlayerActor
		target.is_game_over = true
		target.game_over_reason = reason
	run_state.end_run()
	_sync_run_state_to_all_players()


## The warp home, once the death has been held its full beat. Public and
## delta-free like `evaluate_floor_clear`, but driven only by `_physics_process`:
## calling it directly is what skipping the delay looks like.
func respawn_after_death() -> void:
	if not is_multiplayer_authority():
		return
	_death_armed = false
	_rebirth_waiting = false
	death_deadline_ms = 0
	var dying := _dying_players
	_dying_players = []
	for player in dying:
		_respawn_player_after_death(player)
	run_state._present_level_up_screens()


func _respawn_player_after_death(player: PlayerActor) -> void:
	if player == null or not is_instance_valid(player):
		return
	player.is_dead = false
	player.hp = player.hp_max
	player.will = player.will_max
	player.stamina_component.reset()
	var home := floor_state.last_checkpoint_key
	if home.is_empty() or not warp_to(home, player):
		floor_state.place_at_entry(player)
	corpse_ledger.mark_respawned(player)
	_cancel_run_event_for_peer(player.owner_peer_id)
	var screen := player.screens.rebirth_screen()
	if screen != null:
		screen.close()


func _open_rebirth_choices() -> void:
	if _rebirth_waiting:
		return
	if not run_state.is_active():
		respawn_after_death()
		return
	_death_armed = false
	_rebirth_waiting = true
	death_deadline_ms = 0
	for player in _dying_players:
		if player == null or not is_instance_valid(player):
			continue
		var options := run_state.rebirth_options(player)
		if options.is_empty():
			end_game(player)
			return
		var peer_id := player.owner_peer_id
		if peer_id == multiplayer.get_unique_id():
			var screen := player.screens.rebirth_screen()
			if screen != null:
				screen.open(player, options)
		elif run_state._peer_is_connected(peer_id):
			run_state._present_rebirth.rpc_id(peer_id, peer_id, options, run_state.snapshot())


func complete_rebirth(player: PlayerActor, option_id: String) -> bool:
	if (
		not is_multiplayer_authority()
		or not _rebirth_waiting
		or not run_state.is_active()
		or player == null
		or player.is_game_over
	):
		return false
	if not _dying_players.has(player):
		return false
	if not run_state.rebirth(player, option_id):
		return false
	_dying_players.erase(player)
	_respawn_player_after_death(player)
	if _dying_players.is_empty():
		_rebirth_waiting = false
		_death_armed = false
		death_deadline_ms = 0
	_sync_run_state_to_all_players()
	run_state._present_level_up_screens()
	return true


func _sweep_finished_fades() -> void:
	# A client can receive a replicated hp drop without running the authority's
	# `handle_death`, so discover remote corpses from the tree before measuring
	# their local fade clock.
	for child in actors.get_children():
		if child is not Actor or child is PlayerActor:
			continue
		var actor := child as Actor
		if actor.hp <= 0.0 and not _dying_non_players.has(actor):
			_dying_non_players.append(actor)
	var waiting: Array[Actor] = []
	for held: Variant in _dying_non_players:
		if not is_instance_valid(held):
			continue
		var actor := held as Actor
		if actor.get_parent() != actors:
			continue
		if actor.death_fade_elapsed_ms < actor.death_fade_ms():
			waiting.append(actor)
			continue
		actor.queue_free()
		actors.remove_child(actor)
	_dying_non_players = waiting


## A persona-backed body that fell is the oracle's business: it owes the floor a
## replacement (C4). Reported from here rather than from `Actor` because the
## floor index is the arena's, and an anonymous body is deliberately silent —
## there is no persona behind it to replace.
func _report_persona_death(actor: Actor) -> void:
	if actor.persona_id.is_empty():
		return
	(
		EventSink
		. submit_death(
			{
				"actor": actor.actor_id,
				"floor": floor_index,
				"killer": actor.last_killer_id,
				"t_ms": Time.get_ticks_msec(),
			}
		)
	)


## The debt the oracle stated, flattened onto the body it belongs to. Written as
## replicated state rather than pushed as an RPC, so a client that reconnects
## mid-decision still receives the question.
func _on_debt_received(doc: Dictionary) -> void:
	if not is_multiplayer_authority():
		return
	var player := _player_by_actor_id(String(doc["actor"]))
	if player == null:
		return
	var pending_decay := float(doc["pending_decay"])
	var skills: Array = doc["skills"]
	if pending_decay > 0.0 and skills.is_empty():
		end_game(player)
		return
	player.decay_pending = float(doc["pending_decay"])
	player.decay_floor = int(doc["floor"])
	player.decay_skills = doc["skills"]
	player.decay_seq += 1


func _player_by_actor_id(actor_id: String) -> PlayerActor:
	for child in actors.get_children():
		if child is PlayerActor and (child as PlayerActor).actor_id == actor_id:
			return child as PlayerActor
	return null


## Clearing a floor pays, and what it pays is what a death puts at risk. Per
## player rather than pooled: the currency is carried on the body, and there is
## no shared purse for it to sit in.
func _on_floor_clear() -> void:
	if not is_multiplayer_authority():
		return
	if not _floor_loaded:
		return
	if not run_state.on_floor_clear(floor_index, floor_state.floor_doc):
		return
	for child in actors.get_children():
		if child is PlayerActor:
			(child as PlayerActor).carried_currency += CURRENCY_PER_FLOOR * floor_index
	_sync_run_state_to_all_players()
	run_state._present_level_up_screens()


func _on_floor_load_failed(reason: String) -> void:
	_floor_error = reason
	if floor_state.floor_root == null:
		_floor_loaded = false
	_set_error_label("floor: %s" % reason)


## A plain `Label`, built on first need rather than baked into `arena.tscn`: the
## common case is a floor that loaded, and an empty label parked over every
## playthrough is a node the scene does not need.
func _set_error_label(text: String) -> void:
	var label := get_node_or_null("FloorError") as Label
	if label == null:
		if text.is_empty():
			return
		label = Label.new()
		label.name = "FloorError"
		label.position = Vector2(-FLOOR_HALF_WIDTH_PX, -FLOOR_HALF_HEIGHT_PX)
		add_child(label)
	label.text = text
	label.visible = not text.is_empty()


func _retire_current_floor() -> void:
	for child in actors.get_children():
		if child is Actor and not child is PlayerActor:
			child.queue_free()
			actors.remove_child(child)
	var floor_root := floor_state.floor_root
	if floor_root == null:
		floor_state.room_rects = {}
		floor_state.floor_rect = Rect2()
		return
	remove_child(floor_root)
	floor_root.queue_free()
	floor_state.floor_root = null
	floor_state.room_rects = {}
	floor_state.floor_rect = Rect2()
	_floor_loaded = false


func _personas_by_id(doc: Dictionary) -> Dictionary:
	var by_id: Dictionary = {}
	for persona: Dictionary in doc["personas"]:
		by_id[persona["id"]] = persona
	return by_id


## The floor's rumor pool, keyed for the id -> object resolution `NPCSquare`
## does when a persona is applied (R4). Mirrors `_personas_by_id` exactly.
func _rumors_by_id(doc: Dictionary) -> Dictionary:
	var by_id: Dictionary = {}
	for rumor: Dictionary in doc.get("rumors", []):
		by_id[rumor["id"]] = rumor
	return by_id


## A persona-backed body is named after its persona, and an anonymous one after
## where it stands. That is what lets the oracle map a death back to the persona
## it has to replace (C4) — nothing else on the wire carries the link. An
## anonymous body keeps the room/entry/index scheme, because it has no persona
## to be named after.
func _spawn_actor_id(
	spawn: Dictionary, room_id: String, entry: int, index: int, hostile: bool
) -> String:
	var persona_id: Variant = spawn.get("persona_id")
	if not hostile and persona_id != null and not String(persona_id).is_empty():
		return _npc_actor_id(String(persona_id))
	return "%s:%s:%d:%d" % ["enemy" if hostile else "npc", room_id, entry, index]


## The one place that mints a persona-backed NPC's `actor_id`, so a change to
## the composite's shape cannot land in `_spawn_actor_id` without also landing
## in `apply_refresh` — both key off this exact string when matching against
## `_dispatch_spawns`-minted bodies and the oracle's own death/teaching lookups.
func _npc_actor_id(persona_id: String) -> String:
	return "npc:%s" % persona_id


## The oracle says this floor's document moved. Only the floor actually being
## played is worth re-reading; a refresh for anywhere else is news about a place
## nobody is standing.
func _on_refresh_requested(floor: int) -> void:
	if floor != floor_index:
		return
	floor_loader.load_refresh(floor)


## Stands up the personas a refreshed document has gained, and nothing else.
##
## Deliberately not a rebuild: `build_floor` tears down every body on the floor,
## which mid-fight would be far worse than a stale roster. A persona already
## spawned is skipped, and one already killed stays dead — the same
## `FloorState` dead-spawn record that survives a descent.
func apply_refresh(doc: Dictionary) -> void:
	if not is_multiplayer_authority() or int(doc["floor"]) != floor_index:
		return
	var personas := _personas_by_id(doc)
	var rumor_pool := _rumors_by_id(doc)
	var standing := _spawned_npc_ids()
	var spawns: Array = doc["spawns"]
	for entry in spawns.size():
		var spawn: Dictionary = spawns[entry]
		var persona_id: Variant = spawn.get("persona_id")
		if persona_id == null or String(spawn["actor_kind"]) == HOSTILE_ACTOR_KIND:
			continue
		var full_id := _npc_actor_id(String(persona_id))
		if standing.has(full_id) or floor_state.is_spawn_dead(floor_index, full_id):
			continue
		var center: Vector2 = floor_state.room_centers.get(String(spawn["room"]), Vector2.ZERO)
		var room_id := String(spawn["room"])
		_spawn_npc(
			_spawn_position_for_room(room_id, center),
			personas.get(persona_id, {}),
			full_id,
			rumor_pool
		)


func _entry_room_id(doc: Dictionary) -> String:
	for room: Dictionary in doc.get("rooms", []):
		if String(room.get("kind", "")) == FloorState.ENTRY_ROOM_KIND:
			return String(room["id"])
	return ""


## Entry placement is a safe-room concern rather than the generic centred row:
## the player arrives at the centre, and CharacterBody2D collision resolution
## moves an overlapping player even when its input and velocity are both zero.
## Pick deterministic tile-spaced candidates so multiple social spawns in the
## same entry room stay separate from the player and from one another.
func _spawn_position_for_room(room_id: String, center: Vector2) -> Vector2:
	var entry_room_id := _entry_room_id(floor_state.floor_doc)
	if room_id != entry_room_id:
		return center
	for offset: Vector2 in ENTRY_SPAWN_OFFSETS:
		var candidate := center + offset
		var clear := true
		for child in actors.get_children():
			if child is Actor and (child as Actor).global_position.distance_to(candidate) < TILE_PX:
				clear = false
				break
		if clear:
			return candidate
	return center + ENTRY_SPAWN_OFFSETS[0]


## Which NPC bodies are on the floor right now, read off the tree rather than
## tracked in a field: the tree is the thing that would have to be wrong for a
## duplicate to appear, so asking it directly cannot go stale.
func _spawned_npc_ids() -> Dictionary:
	var ids: Dictionary = {}
	for child in actors.get_children():
		if child is NPCSquare:
			ids[(child as NPCSquare).actor_id] = true
	return ids


## Fleeing and betraying take a square out of *your* fight, not off the floor:
## it is still hostile and still there. Only a disposition that actually moved
## — yield's lift to neutral, or the goodwill behind follow — stops it counting.
func _is_standing_hostile(actor: Actor) -> bool:
	return actor.hp > 0.0 and actor.disposition_kind() == Actor.DISPOSITION_HOSTILE


## The camera's no-floor framing rectangle. It keeps the pre-descent view stable
## while the arena is still showing its placeholder ground.
static func placeholder_floor_rect() -> Rect2:
	return Rect2(
		Vector2(-FLOOR_HALF_WIDTH_PX, -FLOOR_HALF_HEIGHT_PX),
		Vector2(FLOOR_HALF_WIDTH_PX * 2.0, FLOOR_HALF_HEIGHT_PX * 2.0)
	)


## Whether a live floor has replaced the placeholder ground. Camera limits use
## this separately from `current_room_rect_px`: an empty room lookup is a
## corridor sentinel, while an empty room table is the valid no-floor case.
func has_floor() -> bool:
	return not floor_state.room_rects.is_empty()


## The room rectangle the camera should frame at `position`. A floorless arena
## returns the placeholder rectangle; a live floor returns only a containing room
## and uses an empty rectangle as the explicit corridor sentinel.
func current_room_rect_px(position: Vector2) -> Rect2:
	if floor_state.room_rects.is_empty():
		return placeholder_floor_rect()
	for room_id: String in floor_state.room_rects:
		var candidate: Rect2 = floor_state.room_rects[room_id]
		if candidate.has_point(position):
			return candidate
	return Rect2()


## Half-extents of the room the camera should be framing. The one seam the zoom
## rule reads, so B3 has a single place to answer with a live room rect.
func current_room_half_extents_px() -> Vector2:
	var player := _local_player_for_camera()
	var position := floor_state.entry_room_center()
	if player != null:
		position = player.global_position
	var room := current_room_rect_px(position)
	if room.size.x > 0.0 and room.size.y > 0.0:
		return room.size * 0.5
	return Vector2(FLOOR_HALF_WIDTH_PX, FLOOR_HALF_HEIGHT_PX)


func _local_player_for_camera() -> PlayerActor:
	var peer_id := multiplayer.get_unique_id() if multiplayer.has_multiplayer_peer() else 1
	var owned := actor_for_peer(peer_id)
	if owned != null:
		return owned
	for child in actors.get_children():
		if child is PlayerActor:
			return child as PlayerActor
	return null


## Only the authority spawns. A client reaches the same node through
## replication, which is why this returns null there rather than building one.
func spawn_player(peer_id: int) -> Actor:
	if not is_multiplayer_authority():
		return null
	var existing := actor_for_peer(peer_id)
	if existing != null:
		return existing
	var player := spawner.spawn(peer_id) as PlayerActor
	# A peer can ask the server to spawn its body in the same frame the ENet
	# connection reports ready. Defer the optional build snapshot until the peer
	# has entered SceneMultiplayer's peer table; an RPC to that not-yet-known id
	# is rejected by Godot even though the spawn itself is valid.
	call_deferred("_sync_run_state_to", player)
	return player


## `MultiplayerSpawner.spawn_function`: called with the same `peer_id` on
## every peer, and the returned node is added under `spawn_path` by the
## spawner itself. D-AUTH splits authority two ways — movement prediction is
## the owning peer's, but verb resolution (and everything only a verb can
## write, stamina included) stays the server's regardless of who owns the
## body — and this callback is the one place Godot lets a spawned node's
## authority diverge from its spawner's without breaking its
## MultiplayerSynchronizer.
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
	# height_layer, StaminaComponent:current) needs a synchronizer that is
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
func spawn_enemy(at: Vector2, tier: int = 0, actor_id: String = "") -> Actor:
	if not is_multiplayer_authority():
		return null
	var enemy: EnemySquare = load(ENEMY_SCENE).instantiate()
	enemy.actor_id = _resolve_actor_id("enemy:hollow", actor_id)
	enemy.disposition = -1.0
	enemy.tier = tier
	enemy.position = at
	actors.add_child(enemy, true)
	return enemy


## A body that is not a fight. An empty persona is legal — the schema lets
## `actor_kind` and `persona_id` vary independently — and leaves `Actor`'s own
## defaults in place rather than dropping the spawn, which would silently
## under-populate a floor the document legitimately described.
func _spawn_npc(
	at: Vector2, persona: Dictionary = {}, actor_id: String = "", rumor_pool: Dictionary = {}
) -> Actor:
	if not is_multiplayer_authority():
		return null
	var npc: NPCSquare = load(NPC_SCENE).instantiate()
	npc.actor_id = _resolve_actor_id("npc:anonymous", actor_id)
	npc.position = at
	actors.add_child(npc, true)
	npc.apply_persona(persona, rumor_pool)
	return npc


## A caller's own id, or one numbered off the arena's current population. The
## count is read at spawn time and never re-derived, so two bodies of a kind
## added back to back cannot land on the same name.
func _resolve_actor_id(default_prefix: String, actor_id: String) -> String:
	if not actor_id.is_empty():
		return actor_id
	return "%s-%d" % [default_prefix, actors.get_child_count()]


## The floor's own ending: an `EnemySquare` a tier above the hollows around it,
## carrying the document's own pools rather than the scene's defaults, on a
## body half again as wide.
func _spawn_boss(at: Vector2, boss: Dictionary) -> Actor:
	# The same rule the hollows get: a boss already put down does not stand back
	# up because the player walked past on the way somewhere else.
	if floor_state.is_spawn_dead(floor_index, BOSS_ACTOR_ID):
		return null
	var enemy := spawn_enemy(at, int(boss["telegraph_tier"]) + BOSS_TIER_BONUS, BOSS_ACTOR_ID)
	if enemy == null:
		return null
	enemy.hp_max = float(boss["hp_max"])
	enemy.hp = enemy.hp_max
	enemy.will_max = float(boss["will_max"])
	enemy.will = enemy.will_max
	(enemy as EnemySquare).resize_body(BOSS_BODY_PX)
	return enemy


func despawn_player(peer_id: int) -> void:
	var player := actor_for_peer(peer_id)
	_cancel_conversations_for_peer(peer_id)
	_cancel_run_event_for_peer(peer_id)
	if player != null:
		_dying_players.erase(player)
		player.queue_free()
	if _rebirth_waiting and _dying_players.is_empty():
		_rebirth_waiting = false
		_death_armed = false
		death_deadline_ms = 0


func actor_for_peer(peer_id: int) -> PlayerActor:
	for child in actors.get_children():
		if child is PlayerActor and (child as PlayerActor).owner_peer_id == peer_id:
			return child
	return null


func actor_for_id(actor_id: String) -> Actor:
	for child in actors.get_children():
		if child is Actor and (child as Actor).actor_id == actor_id:
			return child as Actor
	return null


func _cancel_conversations_for_npc(npc_actor_id: String) -> void:
	var request_ids: Array[String] = []
	for request_id: String in _pending_conversations:
		var pending: Variant = _pending_conversations[request_id]
		if pending is Dictionary and String((pending as Dictionary).get("npc_actor_id", "")) == npc_actor_id:
			request_ids.append(request_id)
	for request_id: String in request_ids:
		var pending := _pending_conversations.get(request_id, {}) as Dictionary
		conversation_client.cancel(request_id)
		_pending_conversations.erase(request_id)
		var player := actor_for_peer(int(pending.get("peer_id", 0)))
		if player != null:
			var screen := player.screens.conversation_screen()
			if screen != null:
				screen.close()
