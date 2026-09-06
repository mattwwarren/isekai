class_name Arena
extends Node2D

## Squares on a board. Spawning goes through MultiplayerSpawner so a client's
## copy is built by the same replication path a floor's contents will use.

## Fires once, when nothing hostile is left standing (D-SOCIAL).
signal floor_clear

const PLAYER_SCENE := "res://scenes/player_actor.tscn"
const ENEMY_SCENE := "res://scenes/enemy_square.tscn"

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

var _floor_cleared := false

@onready var actors: Node2D = $Actors
@onready var spawner: MultiplayerSpawner = $ActorSpawner


func _ready() -> void:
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


## What stands on a floor is the launch path's call, not the container's — B3
## replaces this with real floor contents, and a bare arena stays bare.
func spawn_enemy(at: Vector2, tier: int = 0) -> Actor:
	if not is_multiplayer_authority():
		return null
	var enemy: EnemySquare = load(ENEMY_SCENE).instantiate()
	enemy.actor_id = "enemy:hollow-%d" % actors.get_child_count()
	enemy.disposition = -1.0
	enemy.tier = tier
	enemy.position = at
	actors.add_child(enemy, true)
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
