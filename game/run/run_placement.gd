class_name RunPlacement
extends Node

## Placing one attribute point (RFC 0017 B2, #1067). The player presses Place on the
## build screen; the authority validates, writes a `placement` frame, and then waits
## to SEE the oracle's answer. The oracle owns the layer of placed points, so the
## game never decides one landed: the ledger (`RunState.attribute_points`) moves
## only by observed growth of the layer a refresh reports, never at send time and
## never from a single answer's presence. A lost or late answer therefore cannot
## drift it, and a refusal the oracle gives is silent on the wire, which is why the
## waits below have bounds.
##
## A flat sibling of `RunState`, `RunAccount` and `RunArmed` under `arena.tscn`,
## reached as `arena.run_placement`, shaped like `RunArmed`: this node holds the
## request, its reply and one in-flight record per body. The layer itself lives on
## `RunState.placed_layers`, which owns the run snapshot (D-JOIN).
##
## Which refresh answers. The oracle sends its `ack` and then the growth refresh as
## two frames on one socket, so a refresh handled while `acked_through()` covers the
## record's frame was generated after the oracle applied the placement. It landed
## when the layer's total reached the record's `base_total` plus its points.
##
## Place stays refused until the previous attempt's OUTCOME is seen, not merely
## acked, because a second frame has a new replay key the oracle cannot dedup and a
## placement cannot be refunded. A record is therefore never dropped at the first
## bound; it is in one of three states, read live from the link buffer:
## - waiting: not acked, under `PLACEMENT_WAIT_MS` since the send. `pending`.
## - no-ack hold: not acked, the bound passed. The screen was told `timed_out`
##   once, the frame is still buffered for replay, and Place is refused `unacked`.
##   There is no outer bound while the link is down: the hold is tied to link
##   liveness and ends on an ack, a death, a leave or a new run.
## - settling: acked. `pending` until an answering refresh arrives or
##   `SETTLE_MS` passes from the first poll that saw the ack. A silent refusal sends
##   no refresh, so that short bound is what ends it.
##
## Every wait on the oracle is a wall-clock deadline: the run clock does not advance
## while a player waits on it. Each read of the clock is annotated, and polled once
## a frame in `_physics_process` against a deadline, so a suite drives time through
## the `_now_ms` seam with no real sleeping.
##
## A request is no more than a proposal. A remote client asks the host through an
## RPC; the host answers with one terminal stage and the run snapshot, at once for a
## refusal and otherwise at conclusion, and the client's own bound covers the wait.

## One terminal stage, as the screen is told it. `refused` carries a `reason`.
signal stage_reached(actor_id: String, stage: String, reason: String)

const REASON_IN_FIGHT := "in_fight"
const REASON_UNAVAILABLE := "unavailable"
const REASON_BAD_ATTRIBUTE := "bad_attribute"
const REASON_NO_LINK := "no_link"
const REASON_UNREPORTED := "unreported"
const REASON_PENDING := "pending"
const REASON_UNACKED := "unacked"
const REASON_NO_POINTS := "no_points"
const REASON_AT_LIMIT := "at_limit"
const REASON_SEND_FAILED := "send_failed"

const STAGE_REFUSED := "refused"
const STAGE_LANDED := "landed"
const STAGE_NOT_LANDED := "not_landed"
const STAGE_TIMED_OUT := "timed_out"

## The host's wait for the oracle to read the frame, before an ack. The link's
## reconnect backoff reaches 8 s, so a short outage can outlast it. Tuning.
const PLACEMENT_WAIT_MS := 10000
## The wait for the answering refresh once an ack covers the frame. Well above the
## milliseconds the oracle takes between its ack and its growth refresh. Tuning.
const SETTLE_MS := 1000
## One client-to-authority RPC leg: the duration `BottomScreen.ANSWER_REPLY_TICKS`
## states, about five seconds.
const REPLY_LEG_MS := 5000
## A remote client's own bound: the host's first terminal reply, plus one RPC leg.
const CLIENT_WAIT_MS := PLACEMENT_WAIT_MS + REPLY_LEG_MS
const POINTS_PER_PLACEMENT := 1

const REFUSAL_IN_FIGHT_TEXT := "You cannot place points during a fight."
const REFUSAL_UNAVAILABLE_TEXT := "You cannot place points right now."
const REFUSAL_BAD_ATTRIBUTE_TEXT := "That is not an attribute."
const REFUSAL_NO_LINK_TEXT := "Placing points needs the game server."
const REFUSAL_UNREPORTED_TEXT := "Waiting for the game server to report your points."
const REFUSAL_PENDING_TEXT := "A point is already being placed."
const REFUSAL_UNACKED_TEXT := "Your last point has not reached the game server yet."
const REFUSAL_NO_POINTS_TEXT := "You have no points to place."
const REFUSAL_AT_LIMIT_TEXT := "That attribute is at its limit."
const REFUSAL_SEND_FAILED_TEXT := "The point could not be sent. Try again."
const REFUSAL_TEXTS := {
	REASON_IN_FIGHT: REFUSAL_IN_FIGHT_TEXT,
	REASON_UNAVAILABLE: REFUSAL_UNAVAILABLE_TEXT,
	REASON_BAD_ATTRIBUTE: REFUSAL_BAD_ATTRIBUTE_TEXT,
	REASON_NO_LINK: REFUSAL_NO_LINK_TEXT,
	REASON_UNREPORTED: REFUSAL_UNREPORTED_TEXT,
	REASON_PENDING: REFUSAL_PENDING_TEXT,
	REASON_UNACKED: REFUSAL_UNACKED_TEXT,
	REASON_NO_POINTS: REFUSAL_NO_POINTS_TEXT,
	REASON_AT_LIMIT: REFUSAL_AT_LIMIT_TEXT,
	REASON_SEND_FAILED: REFUSAL_SEND_FAILED_TEXT,
}

## Seams, so a suite drives the clock and the sync and can force a failed send.
## The clock defaults to the wall clock.
var _now_ms: Callable = _wall_clock_ms  # wall-clock: round-trip (D-AUTH)
var _sync: Callable
var _send_frame: Callable

## `actor_id -> {seq, attribute, points, base_total, sent_at_ms, settle_from_ms,
## timed_out}`. `settle_from_ms` is -1 until the first poll that finds the ack.
var _records: Dictionary = {}


func _ready() -> void:
	set_physics_process(false)
	OracleLink.placed_received.connect(_on_placed_received)
	# The sibling by path, as `RunLevelUp._ready` does: a parent's `@onready` vars
	# are assigned only after every child's `_ready()` has run.
	var arena := _arena()
	if arena == null:
		return
	var run_state := arena.get_node_or_null("RunState") as RunState
	if run_state != null:
		run_state.attribute_points_cleared.connect(forget)


## The one line a refusal reason reads as. An unknown code reads as unavailable.
static func refusal_text(reason: String) -> String:
	return REFUSAL_TEXTS.get(reason, REFUSAL_UNAVAILABLE_TEXT)


## Why `player` cannot place now, or "" when it can. Checked in this order:
## unavailable, in a fight, then (authority only) no link, then not reported,
## pending, (authority only) unacked, no points, and, when an attribute is named,
## not an attribute and at its limit. A client skips the two authority-only checks
## and the screen learns them from the host's reply. The build screen calls this
## with no attribute for the state of the whole section.
func refusal_for(player: PlayerActor, attribute := "") -> String:
	var arena := _arena()
	var reason := _body_refusal(arena, player)
	if not reason.is_empty():
		return reason
	var authority := arena.is_multiplayer_authority()
	if authority and not OracleLink.is_active():
		return REASON_NO_LINK
	reason = _ledger_refusal(arena.run_state, player.actor_id, authority)
	if not reason.is_empty():
		return reason
	return _attribute_refusal(arena.run_state, player.actor_id, attribute)


## Sends one point on `attribute` for `player`, on the authority. Returns the refusal
## reason, or "" when the request was accepted and sent. An accepted request moves
## nothing: the ledger drops when the layer is seen to grow.
func apply(player: PlayerActor, attribute: String) -> String:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority() or player == null:
		return REASON_UNAVAILABLE
	var reason := refusal_for(player, attribute)
	if reason.is_empty() and not ActorAttributes.ATTRIBUTE_KEYS.has(attribute):
		reason = REASON_BAD_ATTRIBUTE
	if reason == REASON_UNACKED:
		print(held_log_line(player.actor_id, attribute))
	if not reason.is_empty():
		return reason
	return _send(arena, player, attribute)


## Whether `actor_id` has a placement in flight that is waiting or settling, which
## is to say not in the no-ack hold. The opposite of `OracleLink.terminal_frames_unacked`:
## a missing socket is exactly why Place must wait.
func is_pending(actor_id: String) -> bool:
	if not _records.has(actor_id):
		return false
	return not _in_no_ack_hold(_records[actor_id])


## Drops `actor_id`'s in-flight record in any state: its body died or left, and a
## record for it would answer to a reborn body. Silent when there was none.
func forget(actor_id: String, reason: String) -> void:
	if not _records.has(actor_id):
		return
	var record: Dictionary = _records[actor_id]
	_records.erase(actor_id)
	print(forgot_log_line(actor_id, reason, str(record["attribute"])))
	_update_polling()


static func sent_log_line(
	actor_id: String, attribute: String, ordinal: int, seq: int, total: int
) -> String:
	return (
		"progress: %s sends placement on %s (ordinal %d, seq %d, layer total %d)"
		% [actor_id, attribute, ordinal, seq, total]
	)


static func not_placed_log_line(
	actor_id: String, attribute: String, after: int, before: int
) -> String:
	return (
		"progress: %s placement on %s not applied (layer total %d, was %d)"
		% [actor_id, attribute, after, before]
	)


static func unanswered_log_line(actor_id: String, attribute: String, waited_ms: int) -> String:
	return (
		"progress: %s placement on %s unanswered after %d ms; the next refresh settles it"
		% [actor_id, attribute, waited_ms]
	)


static func forgot_log_line(actor_id: String, reason: String, attribute: String) -> String:
	return "progress: %s %s drops an in-flight placement on %s" % [actor_id, reason, attribute]


static func held_log_line(actor_id: String, attribute: String) -> String:
	return (
		"progress: %s placement on %s held: an earlier placement frame is not acked yet"
		% [actor_id, attribute]
	)


static func unsettled_log_line(actor_id: String, attribute: String, settle_ms: int) -> String:
	return (
		"progress: %s placement on %s unsettled %d ms after its ack; Place is open again"
		% [actor_id, attribute, settle_ms]
	)


## The owner's request for one point. The authority checks the sender against the body
## it owns before anything else; a forged id is a silent no-op with no reply, as
## `SenderGuard` takes it. A refusal is answered at once; an accepted request is
## answered only when a terminal stage concludes it.
@rpc("any_peer", "call_remote", "reliable")
func _request_placement(actor_id: String, attribute: String) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id <= 0:
		return
	var player := arena.actor_for_peer(sender_id)
	if SenderGuard.refuses_claim(player, actor_id, sender_id, "_request_placement"):
		return
	var reason := apply(player, attribute)
	if not reason.is_empty():
		_send_result(sender_id, actor_id, STAGE_REFUSED, reason)


func _send_result(peer_id: int, actor_id: String, stage: String, reason: String) -> void:
	var arena := _arena()
	if peer_id == multiplayer.get_unique_id() or not arena.run_state._peer_is_connected(peer_id):
		return
	_receive_placement_result.rpc_id(
		peer_id, peer_id, actor_id, stage, reason, arena.run_state.snapshot()
	)


## The authority's reply: the run snapshot first, so the screen reads the authority's
## layer and ledger, then the stage for the screen to show.
@rpc("authority", "call_remote", "reliable")
func _receive_placement_result(
	target_peer_id: int, actor_id: String, stage: String, reason: String, run_snapshot: Dictionary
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
	stage_reached.emit(actor_id, stage, reason)
	var screen := player.screens.build_screen()
	if screen != null:
		screen.resolve_placement(stage, reason)


## Polled every frame while a record exists. Not acked: the first bound tells the
## screen `timed_out` once and keeps the record. Acked: the first poll that sees it
## stamps `settle_from_ms`, and the settle bound ends the record.
func _physics_process(_delta: float) -> void:
	if _records.is_empty():
		set_physics_process(false)
		return
	var now := int(_now_ms.call())  # wall-clock: round-trip (D-AUTH)
	for actor_id: String in _records.keys():
		_poll(actor_id, now)


func _poll(actor_id: String, now: int) -> void:
	var record: Dictionary = _records[actor_id]
	if _is_acked(record):
		if int(record["settle_from_ms"]) < 0:
			record["settle_from_ms"] = now
		elif now - int(record["settle_from_ms"]) >= SETTLE_MS:
			_end_unsettled(actor_id, record)
	elif not bool(record["timed_out"]) and now - int(record["sent_at_ms"]) >= PLACEMENT_WAIT_MS:
		record["timed_out"] = true
		print(unanswered_log_line(actor_id, str(record["attribute"]), PLACEMENT_WAIT_MS))
		_deliver(actor_id, STAGE_TIMED_OUT, "", false)


func _end_unsettled(actor_id: String, record: Dictionary) -> void:
	_records.erase(actor_id)
	print(unsettled_log_line(actor_id, str(record["attribute"]), SETTLE_MS))
	_deliver(actor_id, STAGE_TIMED_OUT, "", false)
	_update_polling()


## The checks that need only the body: an arena and a live body in an active run, and
## then the fight. Returns "" when neither refuses.
func _body_refusal(arena: Arena, player: PlayerActor) -> String:
	if arena == null or player == null or not arena.run_state.is_active():
		return REASON_UNAVAILABLE
	if player.is_dead or player.is_game_over or player.is_downed:
		return REASON_UNAVAILABLE
	if arena.turn_controller.is_combat_for(player):
		return REASON_IN_FIGHT
	return ""


## The checks on the ledger and the layer, in order. `authority` adds the one that
## reads the link buffer.
func _ledger_refusal(run: RunState, actor_id: String, authority: bool) -> String:
	if not PlacedLayer.is_reported(run.placed_layers, actor_id):
		return REASON_UNREPORTED
	if is_pending(actor_id):
		return REASON_PENDING
	if authority and _frame_unacked(actor_id):
		return REASON_UNACKED
	if AttributePoints.unspent_for(run.attribute_points, actor_id) <= 0:
		return REASON_NO_POINTS
	return ""


func _attribute_refusal(run: RunState, actor_id: String, attribute: String) -> String:
	if attribute.is_empty():
		return ""
	if not ActorAttributes.ATTRIBUTE_KEYS.has(attribute):
		return REASON_BAD_ATTRIBUTE
	if PlacedLayer.at_limit(run.placed_layers, actor_id, attribute):
		return REASON_AT_LIMIT
	return ""


func _frame_unacked(actor_id: String) -> bool:
	var buffer := OracleLink.buffer()
	return buffer != null and buffer.has_pending_for(ContractLinkChecks.TYPE_PLACEMENT, actor_id)


func _send(arena: Arena, player: PlayerActor, attribute: String) -> String:
	var run := arena.run_state
	var actor_id := player.actor_id
	var payload := {
		ContractAttributeChecks.ACTOR_FIELD: actor_id,
		ContractAttributeChecks.ATTRIBUTE_FIELD: attribute,
		ContractAttributeChecks.POINTS_FIELD: POINTS_PER_PLACEMENT,
		ContractAttributeChecks.LEVEL_UP_ORDINAL_FIELD:
		maxi(1, AttributePoints.ordinal_for(run.attribute_points, actor_id)),
	}
	var seq := (
		int(_send_frame.call(payload))
		if _send_frame.is_valid()
		else OracleLink.send_placement(payload)
	)
	if seq <= 0:
		return REASON_SEND_FAILED
	var total := PlacedLayer.total_for(run.placed_layers, actor_id)
	_records[actor_id] = {
		"seq": seq,
		"attribute": attribute,
		"points": POINTS_PER_PLACEMENT,
		"base_total": total,
		"sent_at_ms": int(_now_ms.call()),  # wall-clock: round-trip (D-AUTH)
		"settle_from_ms": -1,
		"timed_out": false,
	}
	set_physics_process(true)
	print(
		sent_log_line(
			actor_id,
			attribute,
			AttributePoints.ordinal_for(run.attribute_points, actor_id),
			seq,
			total
		)
	)
	return ""


## A body's layer, as the oracle last counted it. Reconciles the ledger by growth since
## the stored baseline, then lets an acked record conclude. At most one sync per
## refresh: a conclusion's covers it, and otherwise a layer that moved gets one.
func _on_placed_received(actor_id: String, placed: Dictionary) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	if arena.actor_for_id(actor_id) == null:
		return
	var run := arena.run_state
	var had_baseline := PlacedLayer.is_reported(run.placed_layers, actor_id)
	var before := PlacedLayer.total_for(run.placed_layers, actor_id)
	var moved := PlacedLayer.store(run.placed_layers, actor_id, placed)
	var after := PlacedLayer.total_for(run.placed_layers, actor_id)
	if had_baseline and after > before:
		_spend(run, actor_id, after - before)
	if _concludes(actor_id, before, after):
		return
	if moved:
		_sync_to(arena, actor_id)


func _spend(run: RunState, actor_id: String, growth: int) -> void:
	var held := AttributePoints.unspent_for(run.attribute_points, actor_id)
	var taken := AttributePoints.spend(run.attribute_points, actor_id, growth)
	if taken > 0:
		print(
			AttributePoints.spend_log_line(
				actor_id, taken, AttributePoints.unspent_for(run.attribute_points, actor_id)
			)
		)
	if taken < growth:
		print(AttributePoints.overgrowth_log_line(actor_id, growth, held))


## Concludes `actor_id`'s record when an ack covers its frame, and tells the screen.
## Returns whether it did.
func _concludes(actor_id: String, before: int, after: int) -> bool:
	if not _records.has(actor_id):
		return false
	var record: Dictionary = _records[actor_id]
	if not _is_acked(record):
		return false
	_records.erase(actor_id)
	_update_polling()
	if after >= int(record["base_total"]) + int(record["points"]):
		_deliver(actor_id, STAGE_LANDED, "", true)
	else:
		print(
			not_placed_log_line(
				actor_id, str(record["attribute"]), after, int(record["base_total"])
			)
		)
		_deliver(actor_id, STAGE_NOT_LANDED, "", true)
	return true


## Tells the body's screen a terminal stage. A local body is synced (when `sync_first`)
## and told directly; a remote one is sent the stage with the run snapshot, which
## carries the same state.
func _deliver(actor_id: String, stage: String, reason: String, sync_first: bool) -> void:
	var arena := _arena()
	var player := arena.actor_for_id(actor_id) as PlayerActor
	if player == null:
		return
	stage_reached.emit(actor_id, stage, reason)
	if player.owner_peer_id != multiplayer.get_unique_id():
		_send_result(player.owner_peer_id, actor_id, stage, reason)
		return
	if sync_first:
		_sync_to(arena, actor_id)
	var screen := player.screens.build_screen()
	if screen != null:
		screen.resolve_placement(stage, reason)


func _sync_to(arena: Arena, actor_id: String) -> void:
	var player := arena.actor_for_id(actor_id) as PlayerActor
	if player == null:
		return
	if _sync.is_valid():
		_sync.call(player)
	else:
		arena._sync_run_state_to(player)


func _is_acked(record: Dictionary) -> bool:
	var buffer := OracleLink.buffer()
	return buffer != null and buffer.acked_through() >= int(record["seq"])


func _in_no_ack_hold(record: Dictionary) -> bool:
	return bool(record["timed_out"]) and not _is_acked(record)


func _update_polling() -> void:
	set_physics_process(not _records.is_empty())


func _wall_clock_ms() -> int:
	return Time.get_ticks_msec()  # wall-clock: round-trip (D-AUTH)


func _arena() -> Arena:
	return get_parent() as Arena
