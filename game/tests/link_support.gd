class_name LinkSupport
extends RefCounted

## The stub oracle link a suite drives `OracleLink` through without a socket:
## `StubPeer`, the steps that connect, drop and reconnect it, `sent_of_type` and
## the envelope-array filters `first_of_type` / `all_of_type`, `grant_reports`
## (the `grant_report` payloads still buffered, #786), the wire-frame
## builders a suite feeds it (`make_ack_frame` among them), `deliver_frame`
## (feed a built frame and poll), `make_vitals` (a `vitals` object from floats)
## and `read_fixture` (one golden link-message
## fixture, asserted readable), the level-up
## panel's label reader `screen_text`, and `submit_strike_then_parry`, the
## history a mined trigger's suite fires on. Also the skill-XP side of the
## skill offer (#1066): `make_skill_xp_refresh_frame`, `deliver_skill_xp_refresh`
## (which first calls `cover_run_start`), and the shared fight pair
## `start_hostile_fight` and `end_hostile_fight` the two skill-offer suites use
## to put a body in combat and take it out. Not a test suite itself;
## `scripts/game-tests.sh` excludes it. Lives apart from `TestSupport` so that
## file stays under gdlint's `max-file-lines`.

## The words a LISTENING panel always shows while its request is out.
const LISTENING_PHRASE := "Working out your skills from how you have been playing"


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
## with `account`, like `47_hello_with_account.json`; with `capabilities`, like
## `66_hello_with_oracle_capabilities.json` (RFC 0012 proposal). An empty list or
## dictionary is the key's absence, which is what the schema means by none.
static func make_hello_frame(
	seq: int, taunts: Array = [], account: Dictionary = {}, capabilities: Array = []
) -> Dictionary:
	var payload := {"world": TestSupport.ORACLE_WORLD, "last_ack": 0}
	if not taunts.is_empty():
		payload["taunts"] = taunts
	if not account.is_empty():
		payload["account"] = account
	if not capabilities.is_empty():
		payload["capabilities"] = capabilities
	return {"type": "hello", "seq": seq, "payload": payload}


## The live push of a taunt, shaped like `45_refresh_with_taunt.json`: a refresh
## with no top-level `actor` and no growth fields, since each taunt names its own.
static func make_taunt_refresh_frame(seq: int, floor: int, taunts: Array) -> Dictionary:
	return {"type": "refresh", "seq": seq, "payload": {"floor": floor, "taunts": taunts}}


## A skills push (#784), shaped like `73_refresh_with_skills.json`: a refresh
## naming `actor_id` and carrying `skills`, a list of `{id, proficiency}`
## objects. An empty `actor_id` leaves the `actor` key out, the way
## `make_hello_frame` omits an empty field, which builds the off-contract
## "skills without an actor" frame.
static func make_skills_refresh_frame(
	seq: int, floor: int, actor_id: String, skills: Array
) -> Dictionary:
	var payload := {"floor": floor, "skills": skills}
	if not actor_id.is_empty():
		payload["actor"] = actor_id
	return {"type": "refresh", "seq": seq, "payload": payload}


## A refresh carrying `skill_xp` (RFC 0017 A2), shaped like
## `191_refresh_with_skill_xp.json`: `actor_id` and the `{earned, required}`
## object. An empty `actor_id` leaves the `actor` key out, which builds the
## off-contract "skill_xp without an actor" frame.
static func make_skill_xp_refresh_frame(
	seq: int, floor: int, actor_id: String, skill_xp: Dictionary
) -> Dictionary:
	var payload := {"floor": floor, "skill_xp": skill_xp}
	if not actor_id.is_empty():
		payload["actor"] = actor_id
	return {"type": "refresh", "seq": seq, "payload": payload}


## A refresh carrying `placed` (RFC 0017 B2), shaped like
## `173_refresh_with_attributes_and_placed.json`: `actor_id`, the six `attributes` and
## the `placed` layer (a key `placed` omits reads 0, since the schema wants all six).
## An empty `placed` builds a frame with `attributes` and no `placed` key, which is
## what `test_oracle_link_refresh.gd`'s private `_attributes_refresh_frame` builds for
## an attributes-only push; that helper and `test_actor_attributes.gd`'s
## `_refresh_frame` are left in place, as neither suite carries `placed`.
static func make_placed_refresh_frame(
	seq: int, floor: int, actor_id: String, placed: Dictionary, attributes := {}
) -> Dictionary:
	var shown := attributes
	if shown.is_empty():
		shown = {"dex": 50.0, "str": 50.0, "wis": 50.0, "cha": 50.0, "con": 50.0, "lck": 50.0}
	var payload := {"floor": floor, "actor": actor_id, "attributes": shown}
	if not placed.is_empty():
		var layer := {}
		for key: String in ActorAttributes.ATTRIBUTE_KEYS:
			layer[key] = int(placed.get(key, 0))
		payload["placed"] = layer
	return {"type": "refresh", "seq": seq, "payload": payload}


## A `vitals` object built from the three required pool bonuses. `calm` and `body`
## trail them and default to `null`, which means *omit the key* — never `0.0`.
## The two mean the same bonus but are not the same frame, so a test about an
## omitted key cannot silently become a test about a zero one; passing `0.0` is a
## real argument and yields a present key.
static func make_vitals(
	hp: float, will: float, mana: float, calm: Variant = null, body: Variant = null
) -> Dictionary:
	var vitals := {
		ContractLinkChecks.HP_MAX_BONUS_FIELD: hp,
		ContractLinkChecks.WILL_MAX_BONUS_FIELD: will,
		ContractLinkChecks.MANA_MAX_BONUS_FIELD: mana,
	}
	if calm != null:
		vitals[ContractLinkChecks.CALM_BONUS_FIELD] = calm
	if body != null:
		vitals[ContractLinkChecks.BODY_MAX_BONUS_FIELD] = body
	return vitals


## An `ack` from the oracle, shaped like `03_ack.json`: `seq` is the frame's own
## number, `watermark` the highest seq of ours it covers.
static func make_ack_frame(seq: int, watermark: int) -> Dictionary:
	return {"type": "ack", "seq": seq, "payload": {"seq": watermark}}


## Connects the suite's stubbed peer at the shared test address. Passing a peer
## installs it as the factory before configuring and polling the link.
static func connect_oracle_link(peer: StubPeer = null) -> void:
	if peer != null:
		OracleLink.peer_factory = func() -> Variant: return peer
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


## Delivers one oracle candidate to a fresh player's menu and returns the screen (hoisted from
## `test_level_up_panel.gd` for RFC 0018 B2). `suite` owns the arena and the peer's scope; a test
## that needs several screens passes a distinct `actor_id` for each.
static func deliver_one(
	suite: GdUnitTestSuite,
	arena: Arena,
	peer: StubPeer,
	skill_overrides: Dictionary,
	actor_id := "player:one"
) -> LevelUpScreen:
	connect_oracle_link()
	var player := TestSupport.add_player_to_arena(suite, arena, actor_id)
	TestSupport.open_level_up_on_link(suite, arena, player)
	var offer_id := TestSupport.live_offer_id(arena.run_level_up, player.actor_id)
	deliver_offer(
		peer, {"offer_id": offer_id, "candidates": [TestSupport.make_skill(skill_overrides)]}
	)
	return player._level_up_screen()


## The text of the menu button for `choice_id` (hoisted from `test_level_up_panel.gd`).
static func button_text(screen: LevelUpScreen, choice_id: String) -> String:
	return (screen._buttons[choice_id] as Button).text


## An `offer_status` from the oracle (RFC 0012 S5), shaped like fixtures `55..61`:
## `latency_ms` rides the payload only when it is not negative, as the oracle
## leaves it absent until a generation has finished.
static func make_offer_status_frame(
	seq: int, offer_id: String, state := LevelUpScreen.OFFER_STATUS_THINKING, latency_ms := -1
) -> Dictionary:
	var payload := {"offer_id": offer_id, "state": state}
	if latency_ms >= 0:
		payload["latency_ms"] = latency_ms
	return {"type": ContractLinkChecks.TYPE_OFFER_STATUS, "seq": seq, "payload": payload}


## Feeds `peer` an `offer_status` frame (see `make_offer_status_frame`), numbered
## after what it has been sent, and polls so the link reads it.
static func deliver_offer_status(
	peer: StubPeer, offer_id: String, state := LevelUpScreen.OFFER_STATUS_THINKING, latency_ms := -1
) -> void:
	peer.deliver(make_offer_status_frame(peer.sent.size() + 1, offer_id, state, latency_ms))
	OracleLink.poll(TestSupport.LINK_TICK)


## The oracle's `ack` covering every frame the game has written so far, so a
## refresh read after it is one the oracle generated after reading the run's
## own hello (the skill-offer gate's stale-refresh guard, R13). A no-op with no
## link, and with nothing written yet: the schema's ack watermark is at least 1.
static func cover_run_start(peer: StubPeer) -> void:
	# Flushed first: the oracle cannot have read, so cannot cover, a frame the game
	# has buffered but not yet written to the socket.
	OracleLink.poll(TestSupport.LINK_TICK)
	var buffer := OracleLink.buffer()
	if buffer == null or buffer.last_seq() <= 0:
		return
	peer.deliver(make_ack_frame(peer.sent.size() + 1, buffer.last_seq()))
	OracleLink.poll(TestSupport.LINK_TICK)


## Feeds `peer` a `skill_xp` refresh for `actor_id` and polls so the link reads it.
## `cover` first delivers `cover_run_start`; pass false to test the guard itself.
static func deliver_skill_xp_refresh(
	peer: StubPeer, actor_id: String, earned: int, required: int, cover := true
) -> void:
	if cover:
		cover_run_start(peer)
	peer.deliver(
		make_skill_xp_refresh_frame(
			peer.sent.size() + 1, 1, actor_id, {"earned": earned, "required": required}
		)
	)
	OracleLink.poll(TestSupport.LINK_TICK)


## Feeds `peer` a refresh carrying `placed` for `actor_id` (see
## `make_placed_refresh_frame`) and polls so the link reads it. `cover` first delivers
## `cover_run_start`, "an ack covers everything written so far"; pass false to read the
## refresh before the covering ack.
static func deliver_placed_refresh(
	peer: StubPeer, actor_id: String, placed: Dictionary, cover := true, attributes := {}
) -> void:
	if cover:
		cover_run_start(peer)
	peer.deliver(make_placed_refresh_frame(peer.sent.size() + 1, 1, actor_id, placed, attributes))
	OracleLink.poll(TestSupport.LINK_TICK)


## A hostile in reach of `player` with the turn clock enabled: "in combat" for the
## skill-offer gate. Wraps `TestSupport.make_combat_arena`; steps no frame, so the
## caller awaits one physics frame for the gate to sample the fight.
static func start_hostile_fight(
	suite: GdUnitTestSuite, arena: Arena, player: PlayerActor
) -> EnemySquare:
	var fight := TestSupport.make_combat_arena(arena, player)
	arena.turn_controller.enabled = true
	return suite.auto_free(fight["enemy"])


## "Hostile gone": removes `enemy` from the arena so nothing is within reach, and a
## later `start_hostile_fight` can add a hostile under the same id. Steps no frame.
static func end_hostile_fight(enemy: Actor) -> void:
	if enemy.get_parent() != null:
		enemy.get_parent().remove_child(enemy)


## Every Label in the open panel, joined — the listening state is text rather
## than a button, so there is nothing in `_buttons` to assert against.
## The Back button of a second pick: not in `_buttons`, so found by its name.
static func back_button(screen: LevelUpScreen) -> Button:
	return screen.find_child("BackButton", true, false) as Button


static func screen_text(screen: LevelUpScreen) -> String:
	return "\n".join(labels_under(screen))


static func labels_under(node: Node) -> Array:
	var texts: Array = []
	for child in node.get_children():
		if child is Label:
			texts.append((child as Label).text)
		texts.append_array(labels_under(child))
	return texts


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


## The `payload` of every `grant_report` still in `OracleLink`'s buffer, oldest
## first (#786): the one reading path for the reports a received grant enqueued.
static func grant_reports() -> Array:
	var payloads: Array = []
	var pending: Array = OracleLink.buffer().pending()
	for envelope: Dictionary in all_of_type(pending, ContractLinkChecks.TYPE_GRANT_REPORT):
		payloads.append(envelope["payload"])
	return payloads


## A strike, then a parry on the next of `actor_id`'s own turns, submitted through
## `EventSink` the way a resolved verb is, so a `mined:strike_then_parry` trigger's
## window holds its pattern (#781). Built with `PacedEvent.make`, as
## `test_effect_motif_window.gd` builds its events; it skips `resolve_parry`, which
## is a conversion rather than a requested verb. True when the sink took both.
static func submit_strike_then_parry(actor_id: String) -> bool:
	var taken := true
	for step: Array in [[0, "strike"], [1, "parry"]]:
		taken = (
			EventSink.submit(PacedEvent.make(1.0, int(step[0]), str(step[1]), actor_id)) and taken
		)
	return taken


## How many `offer_request` frames `peer` was sent for `actor_id` alone, so a case
## that seeds another body's request counts only the body it is about.
static func offer_requests_for(peer: StubPeer, actor_id: String) -> int:
	var count := 0
	for frame: Dictionary in sent_of_type(peer, ContractLinkChecks.TYPE_OFFER_REQUEST):
		if String(frame["payload"]["actor"]) == actor_id:
			count += 1
	return count


## Feeds `peer` the wire `frame` and polls once so the link reads it. The frame is
## sent as given: unlike `deliver_offer`, nothing numbers or builds it.
static func deliver_frame(peer: StubPeer, frame: Dictionary) -> void:
	peer.deliver(frame)
	OracleLink.poll(TestSupport.LINK_TICK)


## One golden contract fixture, read and parsed under `dir_format` (one `%s` for the
## contract root, one for the file name). Fails the calling case when it is not an
## object; returns `{}` then, so the caller does not crash on the way out.
static func read_fixture(
	suite: GdUnitTestSuite, dir_format: String, file_name: String
) -> Dictionary:
	var doc: Variant = ContractLoader.read_json(
		dir_format % [ContractLoader.contract_dir(), file_name]
	)
	(
		suite
		. assert_bool(doc is Dictionary)
		. override_failure_message("unreadable %s" % file_name)
		. is_true()
	)
	return doc if doc is Dictionary else {}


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
