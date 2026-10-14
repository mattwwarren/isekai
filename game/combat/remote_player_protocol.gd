class_name RemotePlayerProtocol
extends Node

## The reliable client move request and the replicated permission that make a
## remote player's predicted steps settle in the same order on every peer.


func sync_turn_permissions() -> void:
	var turns := get_parent() as TurnBasedCombat
	var arena := turns.get_parent() as Arena if turns != null else null
	if turns == null or arena == null or not turns.is_multiplayer_authority():
		return
	for child in arena.actors.get_children():
		if not child is PlayerActor:
			continue
		var player := child as PlayerActor
		var queued := turns._battle_started and turns._turn_queue.has(player)
		player.turn_queue_member = queued
		player.turn_input_allowed = (
			queued and player == turns._turn_player and turns.phase == TurnBasedCombat.Phase.PLAYER
		)


func send_move_request(player: PlayerActor) -> void:
	if player == null or not player._has_active_multiplayer_peer():
		return
	var sequence := player._begin_remote_move()
	request_remote_player_move_step.rpc_id(1, player.actor_id, player.global_position, sequence)


func receive_legacy_move_request(actor_id: String, sender_id: int) -> void:
	var turns := get_parent() as TurnBasedCombat
	var arena := turns.get_parent() as Arena if turns != null else null
	if turns == null or arena == null or not turns.is_multiplayer_authority():
		return
	if sender_id == 0:
		sender_id = multiplayer.get_unique_id()
	var player := arena.actor_for_peer(sender_id) as PlayerActor
	if SenderGuard.refuses_claim(player, actor_id, sender_id, "request_player_move"):
		return
	if turns._is_audited(player) and not turns._pair_remote_move(player):
		return
	turns._begin_or_join_battle(player, true)
	turns._finish_player_move(player)


@rpc("any_peer", "call_remote", "reliable")
func request_remote_player_move_step(
	actor_id: String, predicted_position: Vector2, sequence: int
) -> void:
	var turns := get_parent() as TurnBasedCombat
	var arena := turns.get_parent() as Arena if turns != null else null
	if turns == null or arena == null or not turns.is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	var player := arena.actor_for_peer(sender_id) as PlayerActor
	if SenderGuard.refuses_claim(player, actor_id, sender_id, "request_remote_player_move_step"):
		return
	player.global_position = predicted_position
	var accepted := turns._pair_remote_move(player)
	if accepted:
		turns._begin_or_join_battle(player)
		turns._finish_player_move(player)
	_ack_remote_player_move(sender_id, player, sequence, accepted)


func _ack_remote_player_move(
	peer_id: int, player: PlayerActor, sequence: int, accepted: bool
) -> void:
	if peer_id <= 1 or player == null:
		return
	_acknowledge_remote_player_move.rpc_id(
		peer_id,
		player.actor_id,
		sequence,
		accepted,
		player.global_position,
		player.turn_queue_member,
		player.turn_input_allowed
	)


@rpc("authority", "call_remote", "reliable")
func _acknowledge_remote_player_move(
	actor_id: String,
	sequence: int,
	accepted: bool,
	server_position: Vector2,
	queued: bool,
	input_allowed: bool
) -> void:
	var turns := get_parent() as TurnBasedCombat
	var arena := turns.get_parent() as Arena if turns != null else null
	if turns == null or arena == null or turns.is_multiplayer_authority():
		return
	var player := arena.actor_for_id(actor_id) as PlayerActor
	if player == null or player.owner_peer_id != multiplayer.get_unique_id():
		return
	player._acknowledge_remote_move(sequence, accepted, server_position, queued, input_allowed)
