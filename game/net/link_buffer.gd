class_name LinkBuffer
extends RefCounted

## The game's side of C1's delivery guarantee: nothing sent is dropped because a
## socket died (RFC 0001 C1).
##
## Two counters, and they are not the same one. The outbound seq is this side's
## own position in its own direction — monotonic from 1, never restarted, so a
## reconnect continues the stream rather than starting a second one the peer
## cannot tell apart from the first. `last_ack` is the highest seq read from the
## *other* direction, which is what a hello reports so the peer knows what to
## resend.
##
## Pruning is cumulative: an ack for seq N drops every buffered frame at or
## below N, not just the one numbered N. That is the whole reason a per-message
## id is not needed on the wire.
##
## The seq lives here and nowhere else, so it restarts at 1 whenever a buffer
## is built — which is what a game process restart does. `epoch()` names this
## buffer's seq stream so the oracle can tell a restarted process's frame from
## a resend of an earlier one (#335).

var _next_seq := 1
var _outbound: Array = []
var _transmitted_through := 0
var _last_ack := 0
var _acked_through := 0
var _epoch := _mint_epoch()


## This buffer's own seq stream, minted once alongside `_next_seq` and never
## changed: an enqueue, an ack and a dropped socket all leave the seq running,
## so they leave the epoch too. A new buffer is a new stream and a new epoch.
func epoch() -> String:
	return _epoch


## Buffers one frame and returns the envelope to send. The envelope stays
## buffered until an ack covers it, because "written to a socket" and
## "delivered" are different claims.
func enqueue(type: String, payload: Variant) -> Dictionary:
	var envelope := {"type": type, "seq": _next_seq, "payload": payload}
	_next_seq += 1
	_outbound.append(envelope)
	return envelope


## Every buffered frame no ack has covered, oldest first.
func pending() -> Array:
	return _outbound


## Whether any buffered frame is one of `types`. A cumulative ack prunes by seq,
## so a frame that is still present is by definition one nothing has acked.
func has_pending_of_type(types: Array) -> bool:
	for envelope: Dictionary in _outbound:
		if types.has(envelope["type"]):
			return true
	return false


## Whether a buffered frame of `type` names `actor` in its payload. Like
## `has_pending_of_type`, a frame still present is one nothing has acked, and a
## dead socket leaves it present.
func has_pending_for(type: String, actor: String) -> bool:
	for envelope: Dictionary in _outbound:
		if _is_for(envelope, type, actor):
			return true
	return false


## Removes every buffered frame of `type` that names `actor` and returns how many
## went. The outbound seq does not move: the peer takes `max` of what it reads, so
## a gap is harmless, and renumbering would break a resend's replay key.
func drop_pending(type: String, actor: String) -> int:
	var kept: Array = []
	for envelope: Dictionary in _outbound:
		if not _is_for(envelope, type, actor):
			kept.append(envelope)
	var dropped := _outbound.size() - kept.size()
	_outbound = kept
	return dropped


## The frames this connection has not written yet — what a flush sends.
func untransmitted() -> Array:
	var out: Array = []
	for envelope in _outbound:
		if envelope["seq"] > _transmitted_through:
			out.append(envelope)
	return out


## Note that everything through `seq` has been written to the current socket.
func mark_transmitted(seq: int) -> void:
	_transmitted_through = maxi(_transmitted_through, seq)


## Drop every buffered frame at or below the peer's cumulative watermark.
func ack(watermark: int) -> void:
	_acked_through = maxi(_acked_through, watermark)
	var kept: Array = []
	for envelope in _outbound:
		if envelope["seq"] > watermark:
			kept.append(envelope)
	_outbound = kept


## The highest seq this side has written, 0 before any. Never moves on an ack.
func last_seq() -> int:
	return _next_seq - 1


## The highest watermark the peer has granted over this side's frames, from an
## `ack` or a `hello`'s `last_ack`: every frame at or below it was read by the peer.
## Kept apart from `pending()` because that cannot answer it: this side's own `ack`
## frames are never acked by the peer, so they stay buffered whatever the peer read.
## A fresh buffer starts at 0. Never moves backwards, and survives a dropped socket.
func acked_through() -> int:
	return _acked_through


## Record the highest seq read from the peer's direction. Never moves backwards:
## a lower seq arriving later is a reordering, not a retraction.
func note_inbound(seq: int) -> void:
	_last_ack = maxi(_last_ack, seq)


## What this side has applied from the peer's direction, for the next hello.
func last_ack() -> int:
	return _last_ack


## The socket is gone. Everything unacked becomes untransmitted again — a frame
## written into a socket that then died was never delivered — while the outbound
## seq deliberately does not move.
func on_disconnected() -> void:
	_transmitted_through = 0


## Process id, a microsecond tick and a random draw: enough to keep two
## processes — or two buffers in one — apart. The contract promises only a
## non-empty string, so nothing may read structure into it.
static func _mint_epoch() -> String:
	# wall-clock: identity, not timing
	return "%d:%d:%d" % [OS.get_process_id(), Time.get_ticks_usec(), randi()]


static func _is_for(envelope: Dictionary, type: String, actor: String) -> bool:
	if envelope["type"] != type:
		return false
	var payload: Variant = envelope["payload"]
	return payload is Dictionary and str((payload as Dictionary).get("actor", "")) == actor
