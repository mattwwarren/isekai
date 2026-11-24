class_name RemotePlayerProtocol
extends Node

## The reliable client move request and the replicated permission that make a
## remote player's predicted steps settle in the same order on every peer, and
## the server-side step audit that judges each remote body's displacement
## against its accepted position (D-AUTH, #497). `TurnBasedCombat` keeps the
## audit's state (`_step_audit`) and its non-move decision gate; this node
## builds the context each judgement reads, reverts what it refuses, and sends
## the owning peer its correction.

const REMOTE_STEP_RELEASED_OFF_TURN := "released_off_turn"
## Tuning constants for a landed body's hold (#1202), not contract. A held body
## farther than this from its landing spot is a stale stream, and is re-pinned.
const LANDING_REPIN_DISTANCE_PX := Arena.TILE_PX
## Physics ticks a landing is held for. Counted like `RemoteStepAudit`'s waits.
const LANDING_HOLD_TICKS := 60
const _LANDING_HOLD_TO := "to"
const _LANDING_HOLD_TICKS_LEFT := "ticks_left"
const _LANDING_HOLD_STALE_SEEN := "stale_seen"
const _LANDING_HOLD_REPINNED_LAST_TICK := "repinned_last_tick"

## actor_id -> {to: Vector2, ticks_left: int, stale_seen: bool}, for bodies the
## server placed on a floor build and the owning peer has been told about.
var _landing_holds: Dictionary = {}

## The parent clock. Its `_arena` is assigned in `TurnBasedCombat._ready`, which
## runs after this child's, so it is read through `_turns` at call time, never
## cached here.
@onready var _turns := get_parent() as TurnBasedCombat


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
	if _is_audited(player) and not _pair_remote_move(player):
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
	var accepted := _pair_remote_move(player)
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


func _pair_remote_move(player: PlayerActor) -> bool:
	# A move RPC is a decision request: it releases before the audit reads combat.
	var released := _turns._release_idle(player, TurnIdleBound.REASON_DECISION)
	var audit_result := _audit_remote_step(player, false)
	if str(audit_result.get(RemoteStepAudit.KEY_KIND, "")) == RemoteStepAudit.KIND_REVERT:
		if released:
			_turns._begin_or_join_battle(player)
		return false
	var join := _turns._may_join_now(player)
	if not _turns._may_decide_now(player) and not join:
		return false
	var anchor := _turns._step_audit.anchor_of(player.actor_id, player.global_position)
	var fighting_at_anchor := (
		player.is_targetable() and _turns._opponent_within_reach(player, anchor)
	)
	# Refused off its turn like the host's releasing step (R6), and before
	# `settle_decision` moves the anchor past anything left to revert.
	if released and fighting_at_anchor and not _turns._may_decide_now(player):
		var result := _turns._step_audit.settle_non_move(player.actor_id, player.global_position)
		_revert_remote_step(player, result, REMOTE_STEP_RELEASED_OFF_TURN)
		_turns._begin_or_join_battle(player)
		return false
	var credit_ok := fighting_at_anchor or join
	_turns._step_audit.settle_decision(player.actor_id, player.global_position, credit_ok)
	return true


func _is_audited(player: PlayerActor) -> bool:
	if (
		player == null
		or _turns._arena == null
		or not _turns.enabled
		or not _turns.is_multiplayer_authority()
	):
		return false
	return multiplayer.has_multiplayer_peer() and not player.is_multiplayer_authority()


func _audit_remote_players() -> void:
	if not _turns.enabled or _turns._arena == null or not multiplayer.has_multiplayer_peer():
		return
	_turns._step_audit.tick()
	var present: Array[String] = []
	var audited: Array[PlayerActor] = []
	for child in _turns._arena.actors.get_children():
		if child is PlayerActor and _is_audited(child as PlayerActor):
			var player := child as PlayerActor
			present.append(player.actor_id)
			audited.append(player)
	# Held landings are pinned before any body is judged, so a stale stream cannot
	# reach physics overlap with a StairsUp inside the round trip (#1202).
	_hold_landed_bodies(audited)
	for player in audited:
		_audit_remote_step(player)
	_turns._step_audit.forget_missing(present)
	_drop_absent_landing_holds(present)


## Re-pins each held body to its landing spot while its owner's stream is stale. A
## hold ends once the owner's stream has matched the spot after a stale one, or
## after `LANDING_HOLD_TICKS`. Tuning, not contract (#1202).
func _hold_landed_bodies(audited: Array[PlayerActor]) -> void:
	for player in audited:
		if not _landing_holds.has(player.actor_id):
			continue
		var hold: Dictionary = _landing_holds[player.actor_id]
		var repinned_last_tick := bool(hold[_LANDING_HOLD_REPINNED_LAST_TICK])
		hold[_LANDING_HOLD_REPINNED_LAST_TICK] = false
		var to: Vector2 = hold[_LANDING_HOLD_TO]
		if player.global_position.distance_to(to) > LANDING_REPIN_DISTANCE_PX:
			hold[_LANDING_HOLD_STALE_SEEN] = true
			player.global_position = to
			hold[_LANDING_HOLD_REPINNED_LAST_TICK] = true
		elif hold[_LANDING_HOLD_STALE_SEEN] and not repinned_last_tick:
			_landing_holds.erase(player.actor_id)
			continue
		hold[_LANDING_HOLD_TICKS_LEFT] = int(hold[_LANDING_HOLD_TICKS_LEFT]) - 1
		if int(hold[_LANDING_HOLD_TICKS_LEFT]) <= 0:
			_landing_holds.erase(player.actor_id)


func _drop_absent_landing_holds(present: Array[String]) -> void:
	for actor_id in _landing_holds.keys():
		if not present.has(actor_id):
			_landing_holds.erase(actor_id)


func _audit_remote_step(player: PlayerActor, pair_opener := true) -> Dictionary:
	if not _is_audited(player):
		return {}
	var id := player.actor_id
	var at := player.global_position
	var ctx := _audit_context(player)
	var from := _turns._step_audit.anchor_of(id, at)
	var result := _turns._step_audit.judge(id, at, ctx)
	match str(result[RemoteStepAudit.KEY_KIND]):
		RemoteStepAudit.KIND_WALK:
			var steps := int(result[RemoteStepAudit.KEY_STEPS])
			# Released first, so the walk is billed in the released state (R9c).
			var released := steps > 0 and _turns._release_idle(player, TurnIdleBound.REASON_STEP)
			for _step: int in steps:
				_turns._arena.on_turn_consumed(player)
			if released:
				_turns._begin_or_join_battle(player)
		RemoteStepAudit.KIND_REVERT:
			var reason := "off_turn"
			if bool(ctx[RemoteStepAudit.CTX_FROZEN]):
				reason = "frozen"
			elif at.distance_to(from) > RemoteStepAudit.LEASH_PX:
				reason = "over_leash"
			_revert_remote_step(player, result, reason)
		_:
			if (
				pair_opener
				and _turns._step_audit.is_held(id)
				and not _turns._battle_running()
				and not bool(ctx[RemoteStepAudit.CTX_FIGHTING_AT_ANCHOR])
				and bool(ctx[RemoteStepAudit.CTX_ENDS_IN_COMBAT])
			):
				_turns._step_audit.settle_decision(id, at, false)
				_turns._begin_or_join_battle(player)
				_turns._finish_player_move(player)
	return result


func _audit_context(player: PlayerActor) -> Dictionary:
	var free_rebase := player.is_dead or player.is_game_over or not _turns._arena.is_floor_loaded()
	var anchor := _turns._step_audit.anchor_of(player.actor_id, player.global_position)
	# A protected body is judged as the same body unprotected (#635).
	var present := player.is_targetable() or player.turn_idle_protected
	return {
		RemoteStepAudit.CTX_FREE_REBASE: free_rebase,
		RemoteStepAudit.CTX_FROZEN:
		not free_rebase and (player.is_downed or _turns._pick_owed(player)),
		RemoteStepAudit.CTX_FIGHTING_AT_ANCHOR:
		present and _turns._opponent_within_reach(player, anchor),
		RemoteStepAudit.CTX_ENDS_IN_COMBAT:
		present and _turns._opponent_within_reach(player, player.global_position),
		RemoteStepAudit.CTX_MAY_DECIDE: _turns._may_decide_now(player),
		RemoteStepAudit.CTX_MAY_JOIN: _turns._may_join_now(player),
	}


func _revert_remote_step(player: PlayerActor, result: Dictionary, reason: String) -> void:
	var to: Vector2 = result[RemoteStepAudit.KEY_TO]
	player.global_position = to
	player.velocity = Vector2.ZERO
	if not bool(result[RemoteStepAudit.KEY_NOTIFY]):
		return
	push_warning("step audit: reverted %s (%s)" % [player.actor_id, reason])
	if _turns._arena.run_state._peer_is_connected(player.owner_peer_id):
		_correct_remote_position.rpc_id(player.owner_peer_id, player.actor_id, to)


@rpc("authority", "call_remote", "reliable")
func _correct_remote_position(actor_id: String, to: Vector2) -> void:
	if _turns.is_multiplayer_authority() or _turns._arena == null:
		return
	var player := _turns._arena.actor_for_id(actor_id) as PlayerActor
	if player != null and player.is_multiplayer_authority():
		player._apply_position_correction(to)


## Tells each owning peer where the server placed its body after a floor build
## (#1202), or after a same-floor placement that has no build of its own: a
## same-floor checkpoint warp and the game-over entry fallback (#1203). A landing
## (an ascent or a cross-floor checkpoint respawn) is written to
## the server's copy only, and the owner's own copy otherwise stays where its entry
## placement left it, so the owner is snapped to the landing spot. Not gated on
## `_is_audited`: the placement defect does not depend on the turn clock.
func send_landings(players: Array[PlayerActor]) -> void:
	if _turns._arena == null or not multiplayer.has_multiplayer_peer():
		return
	if not _turns.is_multiplayer_authority():
		return
	for player in players:
		if player == null or player.is_multiplayer_authority() or player.owner_peer_id <= 1:
			continue
		if not _turns._arena.run_state._peer_is_connected(player.owner_peer_id):
			continue
		_correct_remote_position.rpc_id(
			player.owner_peer_id, player.actor_id, player.global_position
		)
		_landing_holds[player.actor_id] = {
			_LANDING_HOLD_TO: player.global_position,
			_LANDING_HOLD_TICKS_LEFT: LANDING_HOLD_TICKS,
			_LANDING_HOLD_STALE_SEEN: false,
			_LANDING_HOLD_REPINNED_LAST_TICK: false,
		}


func _rebase_remote_bodies() -> void:
	if _turns._arena == null:
		return
	for child in _turns._arena.actors.get_children():
		if child is PlayerActor and _is_audited(child as PlayerActor):
			var player := child as PlayerActor
			_turns._step_audit.rebase(player.actor_id, player.global_position, true)
