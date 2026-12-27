class_name Arena
extends Node2D

## Squares on a board. Spawning goes through MultiplayerSpawner so a client's
## copy is built by the same replication path a floor's contents will use.

## Fires once, when nothing hostile is left standing (D-SOCIAL).
signal floor_clear

## Granted to every player standing when a floor is called clear. Floor 0
## therefore pays nothing, which is the literal consequence of the rule.
const CURRENCY_PER_FLOOR := 10

## The placeholder ground: 40x24 tiles centred on the origin, which is also
## where `FloorSpawner.spawn_player` leaves a body. B3's real floors (D-FLOOR) replace the
## drawn rectangle entirely; these constants exist so distances in the arena
## are expressed in tiles rather than round pixel numbers, and they back the
## `FloorFill`/`FloorBorder` offsets in `arena.tscn` by hand — the same
## convention `Body`'s 24x24 offsets already follow in the actor scenes.
const TILE_PX := 32.0
## Half-extents keep the border (one tile wider on each side, see `arena.tscn`)
## inside the 1152x648 viewport's visible half-extents at the camera's fixed
## zoom of 1.0 (576px / 324px) — 640/384 put the border off-screen entirely.
const FLOOR_HALF_WIDTH_PX := 480.0
const FLOOR_HALF_HEIGHT_PX := 256.0

## B3 wires real floors; every B1 Event reports the ground floor.
@export var floor_index := 0
## Whether a struck body is drawn a reaction (`Clash.react`, RFC 0020 B1). The
## launch bootstrap enables this for every real launch, as it does the turn
## clock. The scene default stays disabled because gdUnit4 suites build bare arena
## fixtures whose strikes must land, and switch it on only to test a reaction.
@export var clash_enabled := false

## Turn-consuming decisions resolved in this run. Reset only when a dedicated host
## starts the next one, unlike `TurnBasedCombat.turn_index`, which counts one
## battle's turns. Nothing in
## production reads it; `test_downed_state.gd` pins which decisions advance it.
var turn_index := 0

var _floor_cleared := false
var _floor_loaded := false
var _floor_error := ""
## Event choices are opened by the server and answered by the owning peer. The
## copied document is the server's pending question; never trust an event or
## choice sent back by a client to identify what it was shown.
var _pending_run_events: Dictionary = {}

@onready var actors: Node2D = $Actors
@onready var spawner: MultiplayerSpawner = $ActorSpawner
@onready var floor_loader: FloorLoader = $FloorLoader
@onready var floor_state: FloorState = $FloorState
@onready var corpse_ledger: CorpseLedger = $CorpseLedger
@onready var run_state: RunState = $RunState
@onready var run_level_up: RunLevelUp = $RunLevelUp
@onready var run_taunt: RunTaunt = $RunTaunt
@onready var run_bottom: RunBottom = $RunBottom
@onready var run_account: RunAccount = $RunAccount
@onready var run_armed: RunArmed = $RunArmed
@onready var run_placement: RunPlacement = $RunPlacement
@onready var status_feed: StatusFeed = $StatusFeed
@onready var turn_controller: TurnBasedCombat = $TurnBasedCombat
@onready var conversation_client: ConversationClient = $ConversationClient
@onready var conversation_flow: ConversationFlow = $ConversationFlow
@onready var game_over: GameOverFlow = $GameOverFlow
@onready var meditation: Meditation = $Meditation
@onready var floor_transitions: FloorTransitions = $FloorTransitions
@onready var floor_spawner: FloorSpawner = $FloorSpawner
@onready var floor_overlay: FloorOverlay = $FloorOverlay
@onready var wanderer_roster: WandererRoster = $WandererRoster
@onready var run_restart: RunRestart = $RunRestart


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


## The name of the floor a node stands on, or empty outside an `Arena` — the same
## bare-fixture fallback as `floor_index_of`, for `FloorState.with_name`.
static func floor_name_of(node: Node) -> String:
	var arena := containing(node)
	return "" if arena == null else arena.floor_state.floor_name()


## "Now" on the run clock for a node, or 0 for any node outside an `Arena` —
## the same bare-fixture fallback as `floor_index_of`. Every gameplay deadline
## is stamped and read against this, never the wall clock (D-WALL).
static func now_tick_of(node: Node) -> int:
	var arena := containing(node)
	return 0 if arena == null else arena.now_tick()


## The run clock's current tick (D-CLOCK): authority-owned, never reset in a run.
func now_tick() -> int:
	return turn_controller.current_tick


func _ready() -> void:
	floor_loader.floor_loaded.connect(build_floor)
	floor_loader.refresh_loaded.connect(floor_spawner.apply_refresh)
	floor_loader.floor_load_failed.connect(_on_floor_load_failed)
	conversation_client.conversation_completed.connect(conversation_flow._on_conversation_completed)
	OracleLink.refresh_requested.connect(_on_refresh_requested)
	OracleLink.vitals_received.connect(_on_vitals_received)
	OracleLink.verbs_received.connect(_on_verbs_received)
	OracleLink.slots_received.connect(_on_slots_received)
	OracleLink.attributes_received.connect(_on_attributes_received)
	OracleLink.proficiency_landed.connect(_on_proficiency_landed)
	floor_clear.connect(_on_floor_clear)
	## Every networked actor routes through the spawner. With a custom
	## `spawn_function`, a plain `add_child` is not an actor replication request;
	## that was why the authority had hostiles while a remote client saw only
	## players/NPCs that arrived through another path. The payload callback builds
	## the same scene and initial state on both peers.
	spawner.spawn_function = floor_spawner._spawn_networked_actor


## The floor's own state is the authority's to decide, the same as any verb's
## outcome (D-AUTH) — a client that decided its own floor was clear would be
## announcing an ending the server had not reached.
func _physics_process(_delta: float) -> void:
	if is_multiplayer_authority():
		evaluate_floor_clear()
		# Polled against a deadline rather than awaited on a `Timer`, the same shape
		# `HitStop` uses: a per-frame comparison is already exact, and it is the only
		# version a suite can test by back-dating the deadline.
		# wall-clock: presentation — the death beat's pacing, not a decision
		if game_over._death_armed and Time.get_ticks_msec() >= game_over.death_deadline_ms:
			game_over.respawn_after_death()
		# A downer that dies while its victim is already down is neither a downing
		# nor a spend, so nothing else re-checks the fall-through (D-DEATH).
		game_over._sweep_downed_without_downer()
	# The authority decides when a body dies, but each peer owns its own drawing
	# clock and therefore its own visual cleanup. A replicated hp drop is enough
	# for a client to discover the corpse; it must not wait for the authority's
	# despawn packet or the fade would be a server-side timing accident.
	game_over._sweep_finished_fades()


## One turn-consuming decision has resolved: a `TurnBasedCombat.TURN_ACTIONS`
## verb, a committed board step, or a `PlayerActor.TURN_MOVE_STEP_PX` walked out
## of combat. No death waits on it: a non-player dies at the blow (D-BRAVEST),
## and a downed player answers from the downed panel, falling through only when
## its ceiling can no longer cover any option.
##
## `deciding_body` is the walker of an out-of-fight step or the player of an
## out-of-fight verb decision, whose decision spends its interval on the run
## clock here (D-CLOCK). A fight's own decisions pass nothing:
## `TurnBasedCombat` already advanced the clock for them, and a second advance
## would spend the turn twice.
func on_turn_consumed(deciding_body: Actor = null) -> void:
	if not is_multiplayer_authority():
		return
	turn_index += 1
	if deciding_body != null:
		turn_controller.advance_out_of_fight(deciding_body)
	HazardTick.after_beat(self)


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
	# The sticky record (RFC 0019 D-CLEANSE): every hostile still present is
	# yielded or talked round, not standing, so it stays down on this floor.
	floor_state.mark_floor_cleansed(floor_index, _standing_hostile_ids())
	floor_clear.emit()
	return true


## The ids of hostiles still on the floor that are not dead but not standing
## either (yielded or talked round). `FloorState` records them as dead spawns so
## a cleansed floor's rebuild does not stand them up hostile again.
func _standing_hostile_ids() -> Array:
	var ids: Array = []
	for child in actors.get_children():
		if child is Actor and (child as Actor).actor_id.begins_with(FloorState.HOSTILE_ID_PREFIX):
			ids.append((child as Actor).actor_id)
	return ids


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


## Where a meditation is allowed to land (D-MEDITATE), asked at the arena's own
## level because that is where the floor's clear flag lives. The hub half of the
## question is `FloorTransitions`'.
func is_neutral_ground(player: PlayerActor) -> bool:
	return is_floor_cleared() or floor_transitions.is_in_the_hub(player)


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
	# Floor overlay bookkeeping for the floor being left and the one being entered
	# (RFC 0012 B11). A left floor stays as it was left (RFC 0019 D-CLEANSE). First,
	# because every field it reads is about to be overwritten: `floor_index` and
	# `floor_state.floor_doc` still describe the outgoing floor here, and
	# `_floor_loaded` is still the answer to "was there one at all".
	var arriving_floor := int(doc["floor"])
	floor_state.enter_floor(arriving_floor, floor_index, _floor_loaded, doc)
	# The wanderers step on the same terms, and are settled before the snapshot
	# below carries them (RFC 0019 B2).
	wanderer_roster.on_transition(arriving_floor, floor_index, _floor_loaded, doc)
	floor_index = arriving_floor
	# MultiplayerSpawner can deliver an existing server roster before the
	# reliable floor-document RPC reaches a late-joining client. The first
	# client build must keep that preloaded roster; otherwise this build removes
	# the only copies and the spawner has no new request to replay them.
	var preserve_preloaded_roster := (
		multiplayer.has_multiplayer_peer()
		and not is_multiplayer_authority()
		and not _floor_loaded
		and floor_state.floor_root == null
	)
	_floor_error = ""
	_set_error_label("")
	_floor_loaded = false
	turn_controller._end_battle()
	_floor_cleared = false
	conversation_flow._cancel_pending_conversations()
	_cancel_pending_run_events()
	_retire_current_floor(preserve_preloaded_roster)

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
	floor_state.corridor_paths = built[FloorBuilder.PATHS_KEY]
	floor_state.room_rects = built["room_rects"]
	floor_state.floor_rect = built["floor_rect"]
	run_state.on_floor_built(floor_index)
	# Send the authoritative document before the server dispatches its replicated
	# floor actors. A joining client can build the geometry first, then receive
	# the same enemy/NPC spawn packets in order rather than briefly moving on the
	# placeholder or deleting a spawn that arrived ahead of the document.
	_sync_floor_to_all_peers()

	# Every build places every player at the entry room first, so that a pending
	# respawn (applied below, once the checkpoint trigger exists) has a starting
	# position to override rather than wherever the new floor happened to build
	# there — inside a wall, or off the map entirely. Placing players before
	# dispatching spawns is also what lets `FloorSpawner._spawn_position_for_room`'s
	# collision check test a real position: run the other way around, an entry-room
	# spawn would check against wherever the player stood on the *previous* floor
	# (#153).
	for child in actors.get_children():
		if child is PlayerActor:
			floor_state.place_at_entry(child as PlayerActor)

	floor_spawner._dispatch_spawns(doc)
	# A wanderer stands only on a floor the party has cleansed, so on one it has
	# already cleansed it is stood now, and otherwise at the clear flip.
	wanderer_roster.spawn_present()
	# Only a boss floor has one (D-CADENCE); elsewhere the stairs are the ending.
	var boss: Dictionary = doc.get("boss", {})
	if not boss.is_empty():
		var boss_room := String(boss["room"])
		floor_spawner._spawn_boss(
			floor_spawner._spawn_position_for_room(boss_room, centers.get(boss_room, Vector2.ZERO)),
			boss
		)
	_place_triggers(doc)
	_place_events(doc, centers)
	corpse_ledger.mount_all(floor_root, floor_index)
	# A pending warp or ascent overrides the one player it names, once the
	# triggers `_place_triggers` just created exist for it to land on.
	var landed := floor_transitions.apply_pending(floor_index)
	# Every body was just placed by the server; the remote step audit takes those
	# placements as accepted, so a frozen body is not reverted to the old floor.
	turn_controller._remote_player_protocol._rebase_remote_bodies()
	# The owning peer's copy was left at its entry room by the local placement, so
	# tell each owner where its body landed (#1202).
	turn_controller._remote_player_protocol.send_landings(landed)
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
		or run_restart.is_withheld(peer_id)
	):
		return
	_receive_floor_document.rpc_id(peer_id, peer_id, floor_state.floor_doc.duplicate(true))
	floor_overlay.sync_to_peer(peer_id)
	wanderer_roster.sync_to_peer(peer_id)
	if _floor_cleared:
		_receive_floor_clear.rpc_id(peer_id, peer_id, floor_index)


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


@rpc("authority", "call_remote", "reliable")
func _receive_floor_clear(target_peer_id: int, cleared_floor: int) -> void:
	if is_multiplayer_authority() or target_peer_id != multiplayer.get_unique_id():
		return
	if cleared_floor != floor_index:
		return
	_set_stairs_clear_marker(true)


func _set_stairs_clear_marker(cleared: bool) -> void:
	if floor_state.floor_root == null:
		return
	var stairs := floor_state.floor_root.get_node_or_null("Stairs") as Stairs
	if stairs != null:
		stairs.set_floor_clear(cleared)


## The entry's own toughness and stat block, not `Actor`'s defaults: what a body
## can take, what its strike costs (D-FODDER) and its attributes and resist (RFC
## 0012 B3) are the document's call. `enemy` is null on every non-authority
## peer, where `FloorSpawner.spawn_enemy` builds no body at all.
func _apply_spawn_toughness(enemy: Actor, spawn: Dictionary) -> void:
	if enemy == null:
		return
	enemy.hp_max = float(spawn["hp_max"])
	enemy.hp = enemy.hp_max
	enemy.verb_controller.verb_params.strike.power = float(spawn["strike_power"])
	ActorAttributes.apply_spawn_block(enemy, spawn)


## The document's own top-level `checkpoint` field is required and `stairs_room`
## names a room on every floor, boss or not, so both triggers always have a room
## to stand in. Added under the floor's root rather than the arena, so they are
## torn down with the geometry they belong to.
func _place_triggers(doc: Dictionary) -> void:
	var stairs := Stairs.new()
	stairs.name = "Stairs"
	stairs.position = floor_state.stairs_down_point()
	floor_state.floor_root.add_child(stairs)

	var checkpoint := Checkpoint.new()
	checkpoint.name = "Checkpoint"
	checkpoint.room_id = String(doc["checkpoint"])
	checkpoint.position = floor_state.checkpoint_point()
	floor_state.floor_root.add_child(checkpoint)

	# The third trigger only exists past the first floor (D-ASCENT), and where it
	# stands is a question about arrival rather than about the document.
	floor_transitions.place_stairs_up(doc)


func _place_events(doc: Dictionary, centers: Dictionary) -> void:
	for event: Dictionary in doc.get("events", []):
		if not RunEventTrigger.is_presented(event):
			continue
		var event_id := String(event.get("id", ""))
		var room_id := String(event.get("room", ""))
		var position: Vector2 = centers.get(room_id, Vector2.ZERO)
		if String(event.get("kind", "")) == ContractVocabulary.MINIBOSS_EVENT_KIND:
			floor_spawner._spawn_miniboss(position, event)
		var trigger := RunEventTrigger.new()
		trigger.name = "Event:%s" % event_id.replace(":", "-")
		trigger.position = position
		trigger.configure(event)
		floor_state.floor_root.add_child(trigger)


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
	var choices := RunUpgrades.event_choices(run_state, event)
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
	# A body held for a level-up pick answers nothing else until it picks (#672);
	# the event stays pending, so the same answer is accepted after the pick.
	if turn_controller._is_held_for_pick(player):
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
		turn_controller._release_and_join(player, TurnIdleBound.REASON_RUN_EVENT)
		_pending_run_events.erase(player.owner_peer_id)
		run_state._refresh_build(player)
		_sync_run_state_to_all_players()
	return accepted


## Why `complete_run_event` refused `player`'s answer, for the asking peer.
func _run_event_refusal(player: PlayerActor) -> String:
	if turn_controller._is_held_for_pick(player):
		return TurnIdleBound.HELD_FOR_PICK_TEXT
	return "That choice is no longer affordable or valid."


func _sync_run_state_to(player: PlayerActor) -> void:
	if player == null or not is_instance_valid(player):
		return
	var peer_id := player.owner_peer_id
	if peer_id == multiplayer.get_unique_id():
		run_state.apply_to_player(player)
		run_level_up._reconcile_level_up_screen(player)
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
		if not floor_transitions.place_at_checkpoint(player, key):
			return false
		# No floor build follows, so nothing else tells the owning client where its
		# body went (#1203). After the write: the send reads the position now.
		var landed: Array[PlayerActor] = [player]
		turn_controller._remote_player_protocol.send_landings(landed)
		return true
	floor_transitions.queue_respawn(target_floor, key, player)
	floor_loader.load_floor(target_floor)
	return true


## The floor half of a `FloorState.checkpoint_key`, or -1. Split on the first
## separator only: a room id carries colons of its own, so `"2:room:0"` is floor 2's
## `room:0` rather than three fields.
static func floor_from_checkpoint_key(key: String) -> int:
	var head := key.get_slice(":", 0)
	return head.to_int() if head.is_valid_int() else -1


## Growth the credit engine has grown on one body (D-VITALS, RFC 0004 B2). Not
## floor state, so unlike `_on_refresh_requested` this never re-reads anything —
## it reaches straight for the body the frame names. A frame naming a body this
## game does not host resolves to null and is silently ignored, the same "not
## mine, no-op" shape `FloorSpawner.apply_refresh`'s own authority guard has.
func _on_vitals_received(actor_id: String, vitals: Dictionary) -> void:
	if not is_multiplayer_authority():
		return
	var player := _player_by_actor_id(actor_id)
	if player == null:
		return
	player.apply_vitals(vitals)


## Proficiency the credit engine has trained into one body's verbs (D-VERBMOD,
## RFC 0004 B3). Same shape as `_on_vitals_received` above, and silent in the
## same two cases: a peer that is not the authority never applies a frame
## (D-AUTH), and a frame naming a body this game does not host resolves to null
## and is dropped. The layer then replicates out from the authority's copy.
func _on_verbs_received(actor_id: String, verbs: Dictionary) -> void:
	if not is_multiplayer_authority():
		return
	var player := _player_by_actor_id(actor_id)
	if player == null:
		return
	player.verb_controller.apply_verb_modifiers(verbs)


## The six attributes the credit engine derives for one body (D-ATTR, RFC 0012
## B2), silent in `_on_vitals_received`'s two cases. Absolute: the frame replaces
## the whole store, then replicates out.
func _on_attributes_received(actor_id: String, attributes: Dictionary) -> void:
	if not is_multiplayer_authority():
		return
	var player := _player_by_actor_id(actor_id)
	if player == null:
		return
	player.attributes = attributes.duplicate()


## The skill slots the oracle counts for one body (RFC 0011 B2). Same
## two silent cases as `_on_vitals_received`. Run state rather than body
## replication: stored on `run_state.body_slots` and synced to that body's own
## peer through the run snapshot, which also refreshes its build screen. An
## unchanged entry syncs nothing, so an oracle repeating `slots` on every
## refresh does not resend the whole snapshot each time.
func _on_slots_received(actor_id: String, slots: Dictionary) -> void:
	if not is_multiplayer_authority():
		return
	var player := _player_by_actor_id(actor_id)
	if player == null:
		return
	if not RunSlots.store(run_state.body_slots, actor_id, slots):
		return
	_sync_run_state_to(player)


## The oracle's skills push changed this body's ledger (#784, R3.1). Connected,
## a skill payment leaves the ledger for the oracle to move, so
## `request_downed_action`'s own check read the pre-payment figure; re-running the
## afford-or-die check here, once the push lands, lets a downed body whose last
## payable skill was drained die through the nothing-left door (D-DOWNED,
## D-DEATH). A handler of `OracleLink.proficiency_landed`, not a
## `SkillLedger.skill_changed` subscriber: the offline `sacrifice_skill` emits
## that too, ahead of its own check, and would kill a body a succeeding struggle
## stands up. Authority-only, like its siblings, and for the frame's actor only;
## the check itself is a no-op for a body that is not downed.
func _on_proficiency_landed(actor_id: String, _changed: int) -> void:
	if not is_multiplayer_authority():
		return
	var player := _player_by_actor_id(actor_id)
	if player == null:
		return
	game_over._check_downed_afford_or_die(player)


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
	_set_stairs_clear_marker(true)
	for peer_id in multiplayer.get_peers():
		if run_restart.is_withheld(int(peer_id)):
			continue
		_receive_floor_clear.rpc_id(int(peer_id), int(peer_id), floor_index)
	# Before the once-per-floor reward's early return: a re-entered cleansed floor
	# ten clears again through here, and the ask's own once-per-body rule keeps it quiet.
	run_bottom.on_floor_clear(floor_index, floor_state.floor_doc)
	if not run_state.on_floor_clear(floor_index, floor_state.floor_doc):
		return
	for child in actors.get_children():
		if child is PlayerActor:
			(child as PlayerActor).carried_currency += CURRENCY_PER_FLOOR * floor_index
	_sync_run_state_to_all_players()
	run_level_up._present_level_up_screens()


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


func _retire_current_floor(preserve_preloaded_roster: bool = false) -> void:
	for child in actors.get_children():
		if child is Actor and not child is PlayerActor:
			if preserve_preloaded_roster:
				continue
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


## Puts the arena back to what a launch starts from, for the run a dedicated host
## starts in place of an ended one (`RunRestart`). The bodies are already out, the
## run's own counters are `RunState.start_run`'s, and `GameOverFlow.end_game` has
## emptied the overlay, the roster and the pending prompts.
func _reset_for_new_run() -> void:
	turn_controller._end_battle()
	turn_controller.current_tick = 0
	turn_index = 0
	_retire_current_floor()
	floor_state.end_run()
	corpse_ledger.end_run()
	floor_transitions.end_run()
	floor_index = 0
	_floor_cleared = false
	_floor_loaded = false
	_floor_error = ""
	_set_error_label("")


## The oracle says this floor's document moved. Only the floor actually being
## played is worth re-reading; a refresh for anywhere else is news about a place
## nobody is standing.
func _on_refresh_requested(floor: int) -> void:
	if floor != floor_index:
		return
	floor_loader.load_refresh(floor)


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


func despawn_player(peer_id: int) -> void:
	var player := actor_for_peer(peer_id)
	conversation_flow._cancel_conversations_for_peer(peer_id)
	_cancel_run_event_for_peer(peer_id)
	run_state._forget_pending_snapshot_for(peer_id)
	if player != null:
		# First, while the body still holds everything a death reads: a body that
		# leaves inside its own death beat dies all the same (D-DEATH).
		game_over.settle_departed(player)
		# Drop only this player's queue slot (D-ORDER) before queue_free
		# invalidates its typed active player reference -- especially important
		# when a disconnect lands during the server's enemy-response phase. A
		# fight still holding other connected players continues for them; an
		# emptied queue ends its own battle, same as any other queue exit (#305).
		turn_controller._remove_from_queue(player)
		run_state._forget_origin_for(player)
		run_state._forget_armed_for(player)
		run_level_up._forget_body(player.actor_id)
		OracleLink.remove_hosted_actor(player.actor_id)
		player.queue_free()
	if game_over._death_armed and game_over._dying_players.is_empty():
		game_over._death_armed = false
		game_over.death_deadline_ms = 0
	# A body that went back and left before reaching the hub never arrives, so it
	# sends no `returned` (D-RETURN); the ones that did may now be all that is left.
	run_bottom.check_run_end()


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
