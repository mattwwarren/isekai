class_name RunArmed
extends Node

## The armed list, changed by its owner (RFC 0016 B2, proposal D-ARMED and
## D-ARMCAP, not yet in ARCHITECTURE.md). A body's owner sends the whole ordered
## list it wants armed, and the authority decides it against the cap, the
## skills the body holds, and the fight. The rules are `ArmedHand`'s; the state is
## `RunState.armed_hands`, which owns the run snapshot, so a joining peer reads
## every hand from the same sync as every other per-body run dictionary (D-JOIN).
##
## A flat sibling of `RunState`, `RunAccount` and `RunBottom` under `arena.tscn`,
## reached as `arena.run_armed`, shaped like `RunAccount`: this node holds the
## request and its reply, and nothing is persisted. The request carries the
## complete list, so a resend is idempotent. The reply always carries the run
## snapshot, so a refusal leaves the client holding the authority's list.
##
## A request is no more than a proposal: the authority refuses an arm in a fight
## (`in_fight`, D-TURN's out-of-fight rule) and refuses a body that is dead,
## downed, game-over or in an inactive run (`unavailable`). The cap is
## `ArmedCap.for_level` on the run's level, never a count this node keeps.

const REASON_IN_FIGHT := "in_fight"
const REASON_UNAVAILABLE := "unavailable"
const REFUSAL_IN_FIGHT_TEXT := "You cannot change what is armed during a fight."
const REFUSAL_OVER_CAP_TEXT := "You can arm at most %d."
const REFUSAL_NOT_HELD_TEXT := "You do not hold that skill."
const REFUSAL_DUPLICATE_TEXT := "That skill is listed twice."
const REFUSAL_NO_HAND_TEXT := "Your character has nothing to arm."
const REFUSAL_UNAVAILABLE_TEXT := "You cannot change what is armed right now."

## The armed list's sync, as a seam: a suite swaps in a counter. Unset, `apply`
## calls the arena's full sync, bound at call time since the arena is not known
## at declaration.
var _sync: Callable


## Changes `player`'s armed list to `ids`, in that order, on the authority. Returns
## the refusal reason, or "" when the list is now `ids`. A request equal to the
## stored list is accepted and changes nothing: no log line and no sync, so a peer
## cannot drive full-snapshot broadcasts at will.
func apply(player: PlayerActor, ids: Array) -> String:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority() or player == null:
		return REASON_UNAVAILABLE
	var run := arena.run_state
	if not run.is_active() or player.is_dead or player.is_game_over or player.is_downed:
		return REASON_UNAVAILABLE
	if arena.turn_controller.is_combat_for(player):
		return REASON_IN_FIGHT
	var held := SkillLedger.skills_for(player.actor_id)
	var reason := ArmedHand.refusal(run.armed_hands, player.actor_id, held, run.level, ids)
	if not reason.is_empty():
		return reason
	if ArmedHand.ids_for(run.armed_hands, player.actor_id) == ids:
		return ""
	ArmedHand.replace(run.armed_hands, player.actor_id, held, run.level, ids)
	print(change_log_line(player.actor_id, ids, ArmedCap.for_level(run.level)))
	if _sync.is_valid():
		_sync.call()
	else:
		arena._sync_run_state_to_all_players()
	return ""


static func change_log_line(actor_id: String, ids: Array, cap: int) -> String:
	var parts := PackedStringArray()
	for skill_id: Variant in ids:
		parts.append(str(skill_id))
	var listed := "none" if parts.is_empty() else ",".join(parts)
	return "armed: %s set %s (cap %d)" % [actor_id, listed, cap]


## The one line a refusal reason reads as on the Armed screen. `cap` is the
## body's current cap, for the over-cap line. An unknown code reads as
## unavailable.
static func refusal_text(reason: String, cap: int) -> String:
	match reason:
		REASON_IN_FIGHT:
			return REFUSAL_IN_FIGHT_TEXT
		ArmedHand.REFUSE_OVER_CAP:
			return REFUSAL_OVER_CAP_TEXT % cap
		ArmedHand.REFUSE_NOT_HELD:
			return REFUSAL_NOT_HELD_TEXT
		ArmedHand.REFUSE_DUPLICATE:
			return REFUSAL_DUPLICATE_TEXT
		ArmedHand.REFUSE_NO_HAND:
			return REFUSAL_NO_HAND_TEXT
	return REFUSAL_UNAVAILABLE_TEXT


## The owner's request for the whole list. The authority checks the sender
## against the body it owns before anything else; a forged id is a silent no-op
## with no reply, as `SenderGuard` takes it.
@rpc("any_peer", "call_remote", "reliable")
func _request_armed_hand(actor_id: String, skill_ids: Array) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id <= 0:
		return
	var player := arena.actor_for_peer(sender_id)
	if SenderGuard.refuses_claim(player, actor_id, sender_id, "_request_armed_hand"):
		return
	var reason := apply(player, skill_ids)
	_send_result(sender_id, actor_id, reason)


func _send_result(peer_id: int, actor_id: String, reason: String) -> void:
	var arena := _arena()
	if peer_id == multiplayer.get_unique_id() or not arena.run_state._peer_is_connected(peer_id):
		return
	_receive_armed_result.rpc_id(peer_id, peer_id, actor_id, reason, arena.run_state.snapshot())


## The authority's reply: the run snapshot first, so the screen reads the
## authority's list, then the reason for the screen to show. Empty reason means
## accepted.
@rpc("authority", "call_remote", "reliable")
func _receive_armed_result(
	target_peer_id: int, actor_id: String, reason: String, run_snapshot: Dictionary
) -> void:
	var arena := _arena()
	if (
		arena == null
		or not multiplayer.has_multiplayer_peer()
		or target_peer_id != multiplayer.get_unique_id()
	):
		return
	var player := arena.run_state._apply_run_snapshot(target_peer_id, run_snapshot, actor_id)
	if player == null:
		return
	var screen := player.screens.armed_screen()
	if screen != null:
		screen.resolve(reason)


func _arena() -> Arena:
	return get_parent() as Arena
