class_name ConversationFlow
extends Node

## One model-backed NPC conversation, from the authority's range check to the
## answer arriving on the asking peer's screen.
##
## A plain child of `arena.tscn` reached as `arena.conversation_flow`, the same
## shape `FloorState` and `CorpseLedger` use. The HTTP transport stays on
## `ConversationClient`; what this owns is who is allowed to ask, which requests
## are in flight, and where each answer is delivered.

## A conversation is a close-range interaction, not a remote command. The
## edge-to-edge check lives on the authority beside every other action gate.
const CONVERSATION_RANGE_PX := 160.0
const MAX_CONVERSATION_MESSAGE_LENGTH := 500

var _pending_conversations: Dictionary = {}
var _conversation_sequence := 0


func _arena() -> Arena:
	return get_parent() as Arena


## Start one model-backed turn after the authority has checked the body, target,
## range and message. The client request id is only a correlation token for the
## owning screen; it never identifies the player or target on the server.
func begin_conversation(
	player: PlayerActor, npc: NPCSquare, message: String, client_request_id: String = ""
) -> bool:
	var arena := _arena()
	if not arena.is_multiplayer_authority() or player == null:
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
		player.get_parent() != arena.actors
		or npc.get_parent() != arena.actors
		or player.is_dead
		or player.is_game_over
	):
		failure = "that conversation target is no longer here"
	elif arena.turn_controller._is_held_for_pick(player):
		failure = TurnIdleBound.HELD_FOR_PICK_TEXT
	elif not npc.is_targetable() or npc.persona_id.is_empty():
		failure = "that NPC has nothing to say"
	elif player.edge_distance_to(npc) > CONVERSATION_RANGE_PX:
		failure = "move closer to the NPC before speaking"
	elif clean_message.is_empty() or clean_message.length() > MAX_CONVERSATION_MESSAGE_LENGTH:
		failure = "your message must contain 1-%d characters" % MAX_CONVERSATION_MESSAGE_LENGTH
	elif _conversation_pending_for_peer(peer_id):
		failure = "the NPC is still considering your last question"
	elif not arena.conversation_client.is_configured():
		failure = "conversation needs a live connection"
	if not failure.is_empty():
		_deliver_conversation_result(
			peer_id, client_request_id, npc.actor_id, npc.persona_id, {}, failure
		)
		return false

	arena.turn_controller._release_and_join(player, TurnIdleBound.REASON_CONVERSATION)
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
	if arena.conversation_client.request(request_id, request_payload(player, npc, clean_message)):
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


## The request the oracle is sent for one conversation turn. The oracle reads the
## persona out of the document of the `floor` it is sent, so a wanderer, which
## stands on a floor its document does not name, sends its home floor
## (`WandererRoster.document_floor`, RFC 0019 B2) and everyone else the floor they
## are on. Until the oracle resolves a persona by id (#1134) that home floor also
## reaches the prompt and the stored turn.
func request_payload(player: PlayerActor, npc: NPCSquare, message: String) -> Dictionary:
	var arena := _arena()
	return {
		"actor": player.actor_id,
		"floor": arena.wanderer_roster.document_floor(npc.persona_id, arena.floor_index),
		"persona_id": npc.persona_id,
		"message": message,
	}


## A remote player never gets to choose which player body the HTTP request uses.
## The sender owns exactly one body, and the target is resolved from this
## server's actor tree before `begin_conversation` sees it.
@rpc("any_peer", "call_remote", "reliable")
func request_conversation(
	player_actor_id: String, npc_actor_id: String, message: String, client_request_id: String
) -> void:
	var arena := _arena()
	if not arena.is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id <= 0:
		return
	var player := arena.actor_for_peer(sender_id)
	if SenderGuard.refuses_claim(player, player_actor_id, sender_id, "request_conversation"):
		return
	var npc := arena.actor_for_id(npc_actor_id) as NPCSquare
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
	var arena := _arena()
	var player := arena.actor_for_peer(peer_id)
	if player == null:
		return
	var persona_name := String(document.get("persona_name", ""))
	if persona_name.is_empty():
		var npc := arena.actor_for_id(npc_actor_id) as NPCSquare
		persona_name = "" if npc == null else npc.persona_name
	var response := String(document.get("response", ""))
	var history: Array = []
	var history_value: Variant = document.get("history", [])
	if history_value is Array:
		history = history_value
	if peer_id == multiplayer.get_unique_id():
		var screen := player.screens.conversation_screen()
		if screen != null:
			screen.receive_result(
				client_request_id, persona_id, persona_name, response, history, reason
			)
		return
	if not arena.run_state._peer_is_connected(peer_id):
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
	var arena := _arena()
	if arena.is_multiplayer_authority() or target_peer_id != multiplayer.get_unique_id():
		return
	var player := arena.actor_for_peer(target_peer_id)
	if player == null:
		return
	var screen := player.screens.conversation_screen()
	if screen != null:
		screen.receive_result(
			client_request_id, persona_id, persona_name, response, history, reason
		)


func _conversation_pending_for_peer(peer_id: int) -> bool:
	for pending: Variant in _pending_conversations.values():
		if pending is Dictionary and int((pending as Dictionary).get("peer_id", 0)) == peer_id:
			return true
	return false


func _cancel_pending_conversations() -> void:
	var arena := _arena()
	arena.conversation_client.cancel_all()
	_pending_conversations.clear()
	for child in arena.actors.get_children():
		if child is PlayerActor:
			var screen := (child as PlayerActor).screens.conversation_screen()
			if screen != null:
				screen.close()


func _cancel_conversations_for_peer(peer_id: int) -> void:
	var arena := _arena()
	var request_ids: Array[String] = []
	for request_id: String in _pending_conversations:
		var pending: Variant = _pending_conversations[request_id]
		if pending is Dictionary and int((pending as Dictionary).get("peer_id", 0)) == peer_id:
			request_ids.append(request_id)
	for request_id: String in request_ids:
		arena.conversation_client.cancel(request_id)
		_pending_conversations.erase(request_id)
	var player := arena.actor_for_peer(peer_id)
	if player != null:
		var screen := player.screens.conversation_screen()
		if screen != null:
			screen.close()


func _cancel_conversations_for_npc(npc_actor_id: String) -> void:
	var arena := _arena()
	var request_ids: Array[String] = []
	for request_id: String in _pending_conversations:
		var pending: Variant = _pending_conversations[request_id]
		if (
			pending is Dictionary
			and String((pending as Dictionary).get("npc_actor_id", "")) == npc_actor_id
		):
			request_ids.append(request_id)
	for request_id: String in request_ids:
		var pending := _pending_conversations.get(request_id, {}) as Dictionary
		arena.conversation_client.cancel(request_id)
		_pending_conversations.erase(request_id)
		var player := arena.actor_for_peer(int(pending.get("peer_id", 0)))
		if player != null:
			var screen := player.screens.conversation_screen()
			if screen != null:
				screen.close()
