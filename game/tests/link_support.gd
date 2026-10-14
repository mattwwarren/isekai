class_name LinkSupport
extends RefCounted

## The stub oracle link a suite drives `OracleLink` through without a socket:
## `StubPeer`, the steps that connect, drop and reconnect it, `sent_of_type` and
## the envelope-array filters `first_of_type` / `all_of_type`, and the wire-frame
## builders a suite feeds it (`make_ack_frame` among them). Not a test suite itself;
## `scripts/game-tests.sh` excludes it. Lives apart from `TestSupport` so that
## file stays under gdlint's `max-file-lines`.


## The wire `offer` payload a suite feeds a stub peer, built to
## `contract/schema/link_message.json`'s `offer` definition — which is
## `{offer_id, candidates, exhausted}` and nothing else.
##
## Deliberately carries no actor: the frame does not either, so a suite
## establishes the correlation the same way the game does, by calling
## `OracleLink.request_offer(actor_id, ...)` first and feeding back the
## `offer_id` it minted.
static func make_offer_frame(overrides: Dictionary = {}) -> Dictionary:
	var payload := {
		"offer_id": "offer:test",
		"candidates": [TestSupport.make_skill()],
		"exhausted": false,
	}
	for key in overrides:
		payload[key] = overrides[key]
	return payload


## One stored taunt as the oracle sends it (D-TAUNT, RFC 0008 A4): the shape of
## each entry in `contract/fixtures/link_message/valid/41_hello_with_taunts.json`
## and `45_refresh_with_taunt.json`. A taunt names its own actor.
static func make_taunt(actor_id: String, floor: int, boss_name: String, text: String) -> Dictionary:
	return {"actor": actor_id, "floor": floor, "boss_name": boss_name, "text": text}


## A hello from the oracle, shaped like `01_hello.json` — or, with `taunts`, like
## `41_hello_with_taunts.json`, the reconnect resend of every taunt still armed;
## with `account`, like `47_hello_with_account.json`. An empty list or dictionary
## is the key's absence, which is what the schema means by none.
static func make_hello_frame(seq: int, taunts: Array = [], account: Dictionary = {}) -> Dictionary:
	var payload := {"world": TestSupport.ORACLE_WORLD, "last_ack": 0}
	if not taunts.is_empty():
		payload["taunts"] = taunts
	if not account.is_empty():
		payload["account"] = account
	return {"type": "hello", "seq": seq, "payload": payload}


## The live push of a taunt, shaped like `45_refresh_with_taunt.json`: a refresh
## with no top-level `actor` and no growth fields, since each taunt names its own.
static func make_taunt_refresh_frame(seq: int, floor: int, taunts: Array) -> Dictionary:
	return {"type": "refresh", "seq": seq, "payload": {"floor": floor, "taunts": taunts}}


## An `ack` from the oracle, shaped like `03_ack.json`: `seq` is the frame's own
## number, `watermark` the highest seq of ours it covers.
static func make_ack_frame(seq: int, watermark: int) -> Dictionary:
	return {"type": "ack", "seq": seq, "payload": {"seq": watermark}}


## Points `OracleLink` at the stub address and polls once, so it is configured and
## the suite's stubbed peer is connected. The suite's teardown resets it.
static func connect_oracle_link() -> void:
	OracleLink.configure(TestSupport.ORACLE_URL, TestSupport.ORACLE_WORLD, "")
	OracleLink.poll(TestSupport.LINK_TICK)


## Drops `peer`'s socket and polls once so the link notices and schedules its retry.
static func drop_link(peer: StubPeer) -> void:
	peer.drop()
	OracleLink.poll(TestSupport.LINK_TICK)


## Drops the link and lets it redial a fresh stub: `drop_link`, a new `StubPeer` installed
## as `OracleLink.peer_factory`, one poll across `BACKOFF_START_S`, one poll to greet.
## Returns the new peer; the caller MUST rebind its own peer variable
## (`_peer = LinkSupport.reconnect_link(_peer)`).
static func reconnect_link(peer: StubPeer) -> StubPeer:
	drop_link(peer)
	var fresh := StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return fresh
	OracleLink.poll(OracleLink.BACKOFF_START_S)
	OracleLink.poll(TestSupport.LINK_TICK)
	return fresh


## Feeds `peer` an `offer` frame built from `overrides` (see `make_offer_frame`),
## numbered after what it has been sent, and polls so the link reads it.
static func deliver_offer(peer: StubPeer, overrides: Dictionary) -> void:
	(
		peer
		. deliver(
			{
				"type": ContractLinkChecks.TYPE_OFFER,
				"seq": peer.sent.size() + 1,
				"payload": make_offer_frame(overrides),
			}
		)
	)
	OracleLink.poll(TestSupport.LINK_TICK)


## The first of `envelopes` whose `type` is `type_name`, or `{}` when none is.
static func first_of_type(envelopes: Array, type_name: String) -> Dictionary:
	for envelope in envelopes:
		if envelope["type"] == type_name:
			return envelope
	return {}


## Every one of `envelopes` whose `type` is `type_name`, in order.
static func all_of_type(envelopes: Array, type_name: String) -> Array:
	var matches: Array = []
	for envelope in envelopes:
		if envelope["type"] == type_name:
			matches.append(envelope)
	return matches


## The frames `peer` was sent whose `type` is `type_name`, in send order.
static func sent_of_type(peer: StubPeer, type_name: String) -> Array:
	return all_of_type(peer.sent, type_name)


## A WebSocketPeer stand-in with only the surface OracleLink actually uses, so a
## drop and a reconnect are a method call rather than a real socket teardown.
class StubPeer:
	extends RefCounted

	var handshake_headers := PackedStringArray()
	var url := ""
	var sent: Array = []
	var state := WebSocketPeer.STATE_CONNECTING

	var _inbox: Array = []

	func connect_to_url(target: String) -> int:
		url = target
		state = WebSocketPeer.STATE_OPEN
		return OK

	func poll() -> void:
		pass

	func get_ready_state() -> int:
		return state

	func get_available_packet_count() -> int:
		return _inbox.size()

	func get_packet() -> PackedByteArray:
		var text: String = _inbox.pop_front()
		return text.to_utf8_buffer()

	func send_text(text: String) -> int:
		sent.append(JSON.parse_string(text))
		return OK

	func close(_code: int = 1000, _reason: String = "") -> void:
		state = WebSocketPeer.STATE_CLOSED

	func deliver(document: Dictionary) -> void:
		_inbox.append(JSON.stringify(document))

	func drop() -> void:
		state = WebSocketPeer.STATE_CLOSED
