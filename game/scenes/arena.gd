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

## The placeholder ground: 40x24 tiles centred on the origin, which is also
## where `spawn_player` leaves a body. B3's real floors (D-FLOOR) replace the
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

## Every checkpoint the player has actually stood on, keyed by
## `checkpoint_key(floor, room)` so two floors' checkpoint rooms cannot collide.
## In memory on the listen server only: v0.1.0 has no save slots (D-SCOPE), and
## a warp destination the server never watched the player reach is a warp to
## somewhere they have not been.
var visited_checkpoints: Dictionary = {}

var _floor_cleared := false
var _floor_root: Node2D = null
var _floor_error := ""

@onready var actors: Node2D = $Actors
@onready var spawner: MultiplayerSpawner = $ActorSpawner
@onready var floor_loader: FloorLoader = $FloorLoader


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


static func checkpoint_key(floor: int, room_id: String) -> String:
	return "%d:%s" % [floor, room_id]


func _ready() -> void:
	floor_loader.floor_loaded.connect(build_floor)
	floor_loader.floor_load_failed.connect(_on_floor_load_failed)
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
	if not is_multiplayer_authority():
		return
	evaluate_floor_clear()


## "Every hostile dead or non-hostile" (D-SOCIAL) — which is what makes the
## thirteen verbs beatable without a strike: a square talked round stops
## counting just as surely as one killed. Public and delta-free so a suite can
## decide when the check runs, the same split `EnemySquare.tick()` uses.
func evaluate_floor_clear() -> bool:
	if _floor_cleared:
		return true
	for child in actors.get_children():
		if child is Actor and _is_standing_hostile(child as Actor):
			return false
	_floor_cleared = true
	floor_clear.emit()
	return true


## Whether the floor has already been called clear. `evaluate_floor_clear()`
## flips a private one-shot; `Stairs` needs to read it after the fact rather
## than re-run the sweep, which would fire the signal a second time.
func is_floor_cleared() -> bool:
	return _floor_cleared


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
	floor_index = int(doc["floor"])
	_floor_cleared = false
	_retire_current_floor()

	var built := FloorBuilder.build(doc)
	_floor_root = built["root"]
	add_child(_floor_root)
	# `add_child` appends, which would put the whole floor after `Actors` in the
	# child list and so draw its room and corridor fills over every body on it —
	# the player and the hollows are invisible until they walk into a gap. Slotted
	# immediately ahead of `Actors` rather than at index 0: the real floor is
	# meant to cover `FloorFill`/`FloorBorder`, the placeholder ground it
	# replaces (D-FLOOR), and index 0 would bury it under them instead.
	move_child(_floor_root, actors.get_index())
	var centers: Dictionary = built["room_centers"]

	_dispatch_spawns(doc, centers)
	var boss: Dictionary = doc["boss"]
	spawn_boss(centers.get(boss["room"], Vector2.ZERO), boss)
	_place_triggers(doc, centers)
	floor_loader.notify_entered(floor_index)


## Hostiles become `EnemySquare`s and everything else an `NPCSquare`; `count` is
## per entry, not per floor, so a document that asks for two bodies gets two.
## They stand in a row centred on the room a tile apart — a fixed rule rather
## than a scattered one, so both peers of a listen server agree without being
## told where anything went.
func _dispatch_spawns(doc: Dictionary, centers: Dictionary) -> void:
	var personas := _personas_by_id(doc)
	var spawns: Array = doc["spawns"]
	for entry in spawns.size():
		var spawn: Dictionary = spawns[entry]
		var room_id := String(spawn["room"])
		var center: Vector2 = centers.get(room_id, Vector2.ZERO)
		var count := int(spawn["count"])
		for index in count:
			var offset := (index - (count - 1) / 2.0) * TILE_PX
			var at := center + Vector2(offset, 0.0)
			var actor_id := "%s:%d:%d" % [room_id, entry, index]
			if String(spawn["actor_kind"]) == HOSTILE_ACTOR_KIND:
				spawn_enemy(at, int(spawn["telegraph_tier"]), "enemy:%s" % actor_id)
				continue
			var persona_id: Variant = spawn["persona_id"]
			spawn_npc(at, personas.get(persona_id, {}), "npc:%s" % actor_id)


## `boss.room` and the document's own top-level `checkpoint` field are both
## required, so both triggers always have a room to stand in. Added under the
## floor's root rather than the arena, so they are torn down with the geometry
## they belong to.
func _place_triggers(doc: Dictionary, centers: Dictionary) -> void:
	var stairs := Stairs.new()
	stairs.name = "Stairs"
	stairs.position = centers.get(doc["boss"]["room"], Vector2.ZERO)
	_floor_root.add_child(stairs)

	var checkpoint_room := String(doc["checkpoint"])
	var checkpoint := Checkpoint.new()
	checkpoint.name = "Checkpoint"
	checkpoint.room_id = checkpoint_room
	checkpoint.position = centers.get(checkpoint_room, Vector2.ZERO)
	_floor_root.add_child(checkpoint)


## Marks a checkpoint room as somewhere the player has actually stood, which is
## the only thing that makes it a warp destination.
func record_checkpoint(room_id: String) -> void:
	if not is_multiplayer_authority():
		return
	visited_checkpoints[checkpoint_key(floor_index, room_id)] = true


## Teleports one player to a visited checkpoint on the floor currently built. A
## key from another floor is refused rather than silently ignored: warping across
## floors means generating one, which v0.1.0's offline sandbox does not do
## (D-SCOPE).
##
## The mover is named rather than swept for. `WarpMenu` only ever exists on the
## local player's own client, but this runs on the authority (D-AUTH, like every
## other floor-state mutator here), where every connected body is in reach — so
## a sweep over `Actors` would make one player's warp drag the whole session.
func warp_to(key: String, player: PlayerActor) -> bool:
	if not is_multiplayer_authority():
		return false
	if player == null or not visited_checkpoints.has(key) or _floor_root == null:
		return false
	var checkpoint := _floor_root.get_node_or_null("Checkpoint") as Checkpoint
	if checkpoint == null or checkpoint_key(floor_index, checkpoint.room_id) != key:
		return false
	player.global_position = checkpoint.global_position
	return true


func _on_floor_load_failed(reason: String) -> void:
	_floor_error = reason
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
	if _floor_root == null:
		return
	remove_child(_floor_root)
	_floor_root.queue_free()
	_floor_root = null


func _personas_by_id(doc: Dictionary) -> Dictionary:
	var by_id: Dictionary = {}
	for persona: Dictionary in doc["personas"]:
		by_id[persona["id"]] = persona
	return by_id


## Fleeing and betraying take a square out of *your* fight, not off the floor:
## it is still hostile and still there. Only a disposition that actually moved
## — yield's lift to neutral, or the goodwill behind follow — stops it counting.
func _is_standing_hostile(actor: Actor) -> bool:
	return actor.hp > 0.0 and actor.disposition_kind() == Actor.DISPOSITION_HOSTILE


## Half-extents of the room the camera should be framing. The one seam the zoom
## rule reads, so B3 has a single place to answer with a live room rect.
func current_room_half_extents_px() -> Vector2:
	# TODO(#69): rewire to the live room rect once B3 (FloorBuilder) merges.
	return Vector2(FLOOR_HALF_WIDTH_PX, FLOOR_HALF_HEIGHT_PX)


## Only the authority spawns. A client reaches the same node through
## replication, which is why this returns null there rather than building one.
func spawn_player(peer_id: int) -> Actor:
	if not is_multiplayer_authority():
		return null
	var existing := actor_for_peer(peer_id)
	if existing != null:
		return existing
	return spawner.spawn(peer_id) as Actor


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
func spawn_npc(at: Vector2, persona: Dictionary = {}, actor_id: String = "") -> Actor:
	if not is_multiplayer_authority():
		return null
	var npc: NPCSquare = load(NPC_SCENE).instantiate()
	npc.actor_id = _resolve_actor_id("npc:anonymous", actor_id)
	npc.position = at
	actors.add_child(npc, true)
	npc.apply_persona(persona)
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
func spawn_boss(at: Vector2, boss: Dictionary) -> Actor:
	var enemy := spawn_enemy(at, int(boss["telegraph_tier"]) + BOSS_TIER_BONUS, "enemy:boss")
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
	if player != null:
		player.queue_free()


func actor_for_peer(peer_id: int) -> PlayerActor:
	for child in actors.get_children():
		if child is PlayerActor and (child as PlayerActor).owner_peer_id == peer_id:
			return child
	return null
