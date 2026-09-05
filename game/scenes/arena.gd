class_name Arena
extends Node2D

## Squares on a board. Spawning goes through MultiplayerSpawner so a client's
## copy is built by the same replication path a floor's contents will use.

const PLAYER_SCENE := "res://scenes/player_actor.tscn"
const ENEMY_SCENE := "res://scenes/enemy_square.tscn"

## B3 wires real floors; every B1 Event reports the ground floor.
@export var floor_index := 0

@onready var actors: Node2D = $Actors
@onready var spawner: MultiplayerSpawner = $ActorSpawner


## Only the authority spawns. A client reaches the same node through
## replication, which is why this returns null there rather than building one.
func spawn_player(peer_id: int) -> Actor:
	if not is_multiplayer_authority():
		return null
	var existing := actor_for_peer(peer_id)
	if existing != null:
		return existing
	var player: PlayerActor = load(PLAYER_SCENE).instantiate()
	player.name = "Player%d" % peer_id
	player.actor_id = "player:%d" % peer_id
	player.owner_peer_id = peer_id
	actors.add_child(player, true)
	player.set_multiplayer_authority(1)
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


func actor_for_peer(peer_id: int) -> Actor:
	for child in actors.get_children():
		if child is Actor and (child as Actor).owner_peer_id == peer_id:
			return child
	return null
