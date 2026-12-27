extends Node

## The game's half of C1's link: events up, grants back down (RFC 0001 C1).
##
## Only the authority ever resolves an offer (D-AUTH) — a joining peer renders
## its starting choice locally and receives the resulting skill through the
## normal replicated ledger, not through the oracle socket — and with no
## `--oracle` there is no link at all, which is the offline sandbox.
##
## A dropped socket is the ordinary case, not an error: the oracle closes on an
## off-contract frame, a laptop sleeps, a container restarts. So everything the
## reconnect needs lives in `LinkBuffer` rather than on the socket, the outbound
## seq survives the drop, and every reconnect opens with a hello reporting what
## this side has applied so the oracle knows what to resend.
##
## `peer_factory` is the seam that lets a test drive a whole connect / drop /
## reconnect cycle without a real socket.

## The oracle has rewritten a floor's document and the arena should re-read it
## (C4). Emitted rather than acted on here: this node owns the socket, not what
## is standing on a floor.
signal refresh_requested(floor: int)

## The candidates one `offer_request` produced (#142). `actor_id` is resolved
## here rather than read off the frame: an `offer` carries only its `offer_id`
## (`contract/schema/link_message.json`), so this node's own correlation table is
## the only thing that can name the player it belongs to.
## `entries` (RFC 0015 B6) holds the `evolve` and `fuse` keys only when the
## oracle sent them; empty otherwise.
signal offer_received(
	offer_id: String, actor_id: String, candidates: Array, exhausted: bool, entries: Dictionary
)

## The credit engine has grown one body's pools (D-VITALS, RFC 0004 B2). Emitted
## rather than applied here for `refresh_requested`'s reason: this node owns the
## socket, not what is standing on a floor.
signal vitals_received(actor_id: String, vitals: Dictionary)

## The oracle's skills push changed `changed` of one body's ledger entries
## (#784): `SkillLedger.apply_proficiencies` already applied it, since the ledger
## is this game's, not a floor's. What depends on the figures standing on a
## floor — the downed afford-or-die re-check (R3.1) — is emitted rather than run
## here for `vitals_received`'s reason: this node owns the socket, not what is
## standing on a floor. Not emitted for a re-send, an unheld id or a refresh
## without `skills`.
signal proficiency_landed(actor_id: String, changed: int)

## The credit engine has trained one body's verbs (D-VERBMOD, RFC 0004 B3). An
## absolute, complete set of per-verb offsets, already clamped on the oracle.
## Emitted rather than applied here for `vitals_received`'s reason: this node
## owns the socket, not what is standing on a floor.
signal verbs_received(actor_id: String, verbs: Dictionary)

## The skill slots one body holds (RFC 0011 B2): `held`, `unlocked`
## and `next_price`, as the oracle last counted them. Emitted rather than stored
## here for `vitals_received`'s reason: this node owns the socket, not the run.
signal slots_received(actor_id: String, slots: Dictionary)

## A body's skill XP toward its next offer (RFC 0017 A2, #1066): `{earned,
## required}`, as the oracle last counted them. Emitted rather than stored here
## for `vitals_received`'s reason: this node owns the socket, not the run. The
## subscriber is `RunLevelUp`'s skill-offer gate.
signal skill_xp_received(actor_id: String, skill_xp: Dictionary)

## The credit engine's six attributes for one body (D-ATTR, RFC 0012 B2): an
## absolute, complete set, already held to all six keys by `receive_frame`'s
## validation. Emitted rather than stored here for `vitals_received`'s reason:
## this node owns the socket, not what is standing on a floor.
signal attributes_received(actor_id: String, attributes: Dictionary)

## One body's placed attribute layer (RFC 0017 B2, #1067): `placed` as the oracle last
## counted it, or `{}` for a refresh that carried `attributes` and no `placed`, which
## is the oracle saying nothing has been placed. Emitted rather than stored here for
## `vitals_received`'s reason: this node owns the socket, not the run. Not emitted
## for a refresh with neither, and not while the body's death is unacked (the fence).
## The subscriber is `RunPlacement`.
signal placed_received(actor_id: String, placed: Dictionary)

## The boss below has a line for one body (D-TAUNT, RFC 0008): once per taunt on
## a `refresh` (the live push) or a `hello` (the reconnect resend of every taunt
## still armed). Relayed unconditionally, with no dedup: whether the line should
## show is `RunTaunt`'s question, not the socket's.
signal taunt_received(actor_id: String, taunt: Dictionary)

## The account from above (RFC 0010 A4, B2): `{rotation, text}`, the one
## paragraph the world serves, on every `hello` and never on a `refresh`.
## Relayed unconditionally, with no dedup, for `taunt_received`'s reason: whether
## it shows is `RunAccount`'s question, not the socket's.
signal account_received(account: Dictionary)

## Where one offer stands (RFC 0012 A10, D-WALL): `queued`, `thinking` or
## `validating`, presentation only. Emitted on every status for an offer this
## process asked for, with no dedup, for `taunt_received`'s reason: whether the
## line changes is the menu's question. An empty `state` withdraws the line,
## because the connection that said it is gone or the offer was replaced.
signal offer_status_received(offer_id: String, actor_id: String, state: String)

const BACKOFF_START_S := 0.5
const BACKOFF_MAX_S := 8.0
const TOKEN_HEADER := "X-Isekai-Token"
## The frames that close a run or a body's part in it. Losing one on a scene
## reload is the loss `terminal_frames_unacked()` lets a screen wait out.
const TERMINAL_FRAME_TYPES := [
	ContractLinkChecks.TYPE_RUN_ENDED,
	ContractLinkChecks.TYPE_DEATH,
	ContractLinkChecks.TYPE_RETURNED,
]

var peer_factory: Callable = default_peer_factory()

var _base_url := ""
var _world := ""
var _token := ""
var _buffer: LinkBuffer = null
var _peer: Variant = null
var _greeted := false
var _backoff := BACKOFF_START_S
var _retry_in := 0.0

# R8: send time per outbound event seq, settled into a round trip once an
# inbound ack/hello watermark covers it.
var _event_sent_at_ms: Dictionary = {}
var _round_trips: Array = []

# `offer_id -> actor_id` for every offer still in flight. Minted here because
# this is where the request is minted, and kept across a dropped socket for the
# same reason the outbound buffer is: an unacked `offer_request` is replayed on
# reconnect, so its answer can still arrive.
var _offer_actors: Dictionary = {}
# `offer_id -> state`: the last `offer_status` per offer in flight, cached as it
# arrives so a menu that opens later reads it. Silence leaves it unchanged; only
# an answer, a choice, a release, a replacing request, a socket loss or a new
# link ends it. Unlike `_offer_actors` it is cleared on `_on_socket_lost`: the
# oracle dedups statuses per connection, and a new one restates them.
var _offer_states: Dictionary = {}
# Per-link-session counter for offer ids. Uniqueness across sessions comes from the
# buffer's epoch in the id (#1152), not from this counter, which `shutdown` resets.
var _next_offer_seq := 0
# Offers that arrived for an id this process never minted (#613). Expected, not a
# fault: the oracle holds a ready offer for the actor that asked and cannot tell
# a restarted game from the one that asked (a listen host is always `player:1`),
# and a replayed request can be answered after `release_offer`. Counted so a test
# can see it, reset with the link's other per-link state in `shutdown`.
var _unknown_offers_dropped := 0

# One record per body whose last death bought a slot (#567):
# `{actor_id: {"seq": int, "named": PackedStringArray, "acked": bool}}`. An
# ack/hello watermark covering `seq` marks it acked, and the first slots refresh
# for that body after that is the oracle's answer. Kept across a dropped socket,
# like `_offer_actors`, since the replay is expected to answer it; cleared on
# `shutdown`.
var _bought_keeps: Dictionary = {}

# `actor -> seq` of the death frame last reported for it (RFC 0017 B2): a placed
# layer read for that actor while `acked_through()` is below the seq is ignored,
# because the oracle acks the death only after applying it, so a layer read
# before the ack may be the dead body's. Kept across a dropped socket, since the
# replay is expected to lift it; cleared on `shutdown`.
var _death_fences: Dictionary = {}

# The bodies this client plays, which is what scopes the oracle's resend of
# durable growth on hello (RFC 0004 A2). Game state rather than link state: a
# body stays spawned across a reconnect, so this survives one.
var _hosted_actors: Array[String] = []

# The run this link's hellos name (D-RUN, RFC 0010 B1): `"<link epoch>:<seed>"`,
# minted by `name_run`. Empty offline, and before the game has started a run.
var _run_id := ""

# What the oracle on the current socket says it can read (RFC 0012 proposal), and
# the frames that wait on it. Link-session state: reset whenever the socket
# opens, drops or shuts down, and set again by the oracle's next hello.
var _capabilities := LinkCapabilities.new()


## The real socket, wrapped so a test can swap it and put the default back.
static func default_peer_factory() -> Callable:
	return func() -> Variant: return WebSocketPeer.new()


## The print line a hello emits, factored out for the same reason
## `EventSink.death_log_line` is: a `print()` line's content is otherwise not
## assertable. `none` stands in for a hello that names no run.
static func hello_log_line(payload: Dictionary) -> String:
	return (
		"link_hello: run=%s actors=%d"
		% [payload.get("run", "none"), (payload.get("actors", []) as Array).size()]
	)


## The print line a frame skipped at the transmit point emits, factored out for
## `hello_log_line`'s reason: the oracle on this socket has not advertised the
## capability the frame needs (RFC 0012 proposal). A skip, not an error.
static func withheld_log_line(envelope: Dictionary) -> String:
	return (
		"link_withheld: type=%s seq=%d needs=%s"
		% [
			envelope["type"],
			int(envelope["seq"]),
			LinkCapabilities.REQUIRES.get(envelope["type"], "none"),
		]
	)


## The oracle's floor routes are HTTP; the link is the same origin over ws.
static func link_url(base_url: String, world: String) -> String:
	var origin := base_url.strip_edges().trim_suffix("/")
	if origin.begins_with("https://"):
		origin = "wss://" + origin.trim_prefix("https://")
	elif origin.begins_with("http://"):
		origin = "ws://" + origin.trim_prefix("http://")
	return "%s/worlds/%s/link" % [origin, world]


func _ready() -> void:
	EventSink.event_submitted.connect(_on_event_submitted)
	EventSink.death_submitted.connect(_on_death_submitted)
	EventSink.downed_submitted.connect(_on_downed_submitted)
	EventSink.panel_resolved_submitted.connect(_on_panel_resolved_submitted)
	EventSink.meditate_submitted.connect(_on_meditate_submitted)
	EventSink.returned_submitted.connect(_on_returned_submitted)
	EventSink.run_ended_submitted.connect(_on_run_ended_submitted)
	EventSink.world_shaped_submitted.connect(_on_world_shaped_submitted)


## Same argument order as `FloorLoader.configure`, and pointed at the same
## oracle: an empty base URL is the offline sandbox and opens nothing.
func configure(base_url: String, world: String, token: String) -> void:
	# Which bodies this process plays is not the socket's to forget. `_start_server`
	# spawns the listen server's own player before this call (`game_bootstrap.gd`),
	# so the `shutdown()` below would otherwise drop that registration on the floor
	# and the first hello would ask for no resend at all. An explicit `shutdown()`
	# is the link going away for good and still clears the list.
	var hosted := _hosted_actors.duplicate()
	shutdown()
	_hosted_actors = hosted
	_base_url = base_url.strip_edges()
	_world = world
	_token = token
	if _base_url.is_empty():
		return
	_buffer = LinkBuffer.new()
	_open()


func shutdown() -> void:
	if not _round_trips.is_empty():
		print(
			(
				"link: median event round trip %.1fms over %d event(s)"
				% [_median_round_trip_ms(), _round_trips.size()]
			)
		)
	if _peer != null:
		_peer.close()
	_peer = null
	_buffer = null
	_greeted = false
	_capabilities.reset()
	_backoff = BACKOFF_START_S
	_retry_in = 0.0
	_event_sent_at_ms.clear()
	_round_trips.clear()
	# Cleared here but deliberately not in `_on_socket_lost`: a new link is a new
	# world, while a dropped socket is one the replay is expected to answer over.
	# `_offer_states` is the exception: it is cleared on both, see its own comment.
	_offer_actors.clear()
	_offer_states.clear()
	_unknown_offers_dropped = 0
	_bought_keeps.clear()
	_death_fences.clear()
	_hosted_actors.clear()
	_run_id = ""
	_next_offer_seq = 0


func is_active() -> bool:
	return _buffer != null


func buffer() -> LinkBuffer:
	return _buffer


## True while a frame that closes a run (`run_ended`, `death`, `returned`) is still
## buffered with no ack covering it, on a link whose socket exists. A scene reload
## calls `configure()`, which drops the buffer, so a screen about to reload waits
## on this first. It scans for the terminal types rather than asking whether the
## buffer is empty: `receive_frame` enqueues the game's own `ack` for every inbound
## frame and the oracle never acks one, so on a live link the buffer is never
## empty. No socket means no ack can arrive, so there is nothing to wait for.
func terminal_frames_unacked() -> bool:
	if _buffer == null or _peer == null:
		return false
	return _buffer.has_pending_of_type(TERMINAL_FRAME_TYPES)


## Sends one `placement` (RFC 0017 B2): `payload` is `{actor, attribute, points,
## level_up_ordinal}`, stamped here with this link's `epoch` so a resend is the
## identical frame. Returns the frame's seq, which `acked_through()` reaches once the
## oracle has read it, or 0 when nothing was sent: no link, or a payload the contract
## refuses. Validated before it is enqueued, as `_report_grant` does: an off-contract
## frame closes the socket with 1008 and, replayed by the buffer, close-loops the link.
func send_placement(payload: Dictionary) -> int:
	if _buffer == null:
		return 0
	var stamped := _with_epoch(payload)
	var errors: Array = ContractLoader.validate(ContractLinkChecks.TYPE_PLACEMENT, stamped)
	if not errors.is_empty():
		push_error("link: placement rejected: %s" % str(errors))
		return 0
	return int(_buffer.enqueue(ContractLinkChecks.TYPE_PLACEMENT, stamped)["seq"])


## Asks the oracle what `actor_id` has earned at `level`, and returns the
## `offer_id` minted for it (empty with no link at all, which is the offline
## sandbox). `prefetch` is true when the request went out ahead of the menu.
##
## One live offer per actor: an actor that already has one is a reconnect replay
## rather than an ordinary case, since `RunLevelUp` checks its own slot first.
func request_offer(actor_id: String, level: int, prefetch: bool) -> String:
	if _buffer == null or actor_id.is_empty():
		return ""
	for live_id: String in _offer_actors.keys():
		if String(_offer_actors[live_id]) == actor_id:
			push_error("link: offer request for %s superseded a still-live entry" % actor_id)
			var held := _offer_states.has(live_id)
			_forget_offer(live_id)
			# Withdrawn as a dropped socket withdraws it: nothing waits on it now.
			if held:
				offer_status_received.emit(live_id, actor_id, "")
	_next_offer_seq += 1
	# #1152: the session nonce is the link buffer's epoch, colons turned into hyphens
	# so the id keeps its `offer:<actor>:<nonce>:<seq>` shape. It is fixed per buffer,
	# so a socket drop replays the same id while a new link session never repeats one.
	var nonce := _buffer.epoch().replace(":", "-")
	var offer_id := "offer:%s:%s:%d" % [actor_id, nonce, _next_offer_seq]
	_offer_actors[offer_id] = actor_id
	(
		_buffer
		. enqueue(
			ContractLinkChecks.TYPE_OFFER_REQUEST,
			{"actor": actor_id, "level": level, "offer_id": offer_id, "prefetch": prefetch},
		)
	)
	return offer_id


## Names the candidate the player took. The correlation ends here: an offer with
## a stated outcome has nothing left to arrive for. A non-empty `entry` (RFC 0015
## B6: `evolve_id` or `fuse_ids`, from `LevelUpEntries.choice_frame`) names the
## entry pick instead of a candidate; it replaces `skill_id` and `declined`.
func send_offer_choice(offer_id: String, skill_id: String, entry := {}) -> void:
	if _buffer == null:
		return
	var payload := {"offer_id": offer_id, "skill_id": skill_id, "declined": false}
	if not entry.is_empty():
		payload = {"offer_id": offer_id}
		payload.merge(entry)
	_buffer.enqueue(ContractLinkChecks.TYPE_OFFER_CHOICE, payload)
	_forget_offer(offer_id)


## Forgets an offer without telling the oracle anything. The caller has stopped
## waiting for it — a cached late answer spent, or a request that timed out —
## and neither is an outcome the wire has a frame for. Also runs the moment an
## offer's candidates are handed to the local screen, tracked from then on via
## `presented_offer_id` instead of the wire correlation.
func release_offer(offer_id: String) -> void:
	_forget_offer(offer_id)


## The last state the oracle reported for `offer_id` (RFC 0012 A10, D-WALL), or
## empty when none is held: never reported, answered, forgotten, or reported on
## a connection that has since dropped.
func offer_state(offer_id: String) -> String:
	return String(_offer_states.get(offer_id, ""))


## Asks the oracle to hand over any offer it has ready, by sending an `ack`
## carrying the inbound watermark (#609). The oracle only ever replies to a frame
## it was sent, and a level-up menu that is listening sends none, so a finished
## offer would otherwise sit until the listening deadline. The oracle drains its
## ready offers for the actors this socket hosts when it handles an `ack`; the
## answer arrives as an ordinary `offer` frame, through `offer_received`.
##
## Returns whether a frame was queued. Nothing is sent offline, with the socket
## down or not yet greeted, or before any frame has been received: the contract
## refuses an `ack` below seq 1, and an invalid frame makes the oracle close the
## socket. The caller owns the throttle (`RunLevelUp.OFFER_POLL_INTERVAL_MS`):
## called every frame this would queue an `ack` per frame and make the oracle
## drain each time.
func request_ready_offers() -> bool:
	if _buffer == null or _peer == null or not _greeted:
		return false
	var watermark := _buffer.last_ack()
	if watermark < 1:
		return false
	_buffer.enqueue(ContractLinkChecks.TYPE_ACK, {"seq": watermark})
	return true


## Registers a body this client plays, per RFC 0004 A2's `hello.actors`: what
## scopes the oracle's resend of durable growth on hello. Idempotent by id. If
## the socket has already greeted, a fresh hello goes out immediately carrying
## the widened list.
func add_hosted_actor(actor_id: String) -> void:
	if actor_id.is_empty() or _hosted_actors.has(actor_id):
		return
	if _hosted_actors.size() >= ContractLinkChecks.MAX_HELLO_ACTORS:
		push_error(
			(
				"link: hosted actors already at the hello cap (%d)"
				% ContractLinkChecks.MAX_HELLO_ACTORS
			)
		)
		return
	_hosted_actors.append(actor_id)
	if _greeted and _buffer != null:
		_enqueue_hello()


## Names the run this link is in, from its epoch and the run's seed (D-RUN, RFC
## 0010 B1), and returns the id: empty with no link, which is the offline sandbox
## and also a launch whose link is not configured yet. A changed id after the
## socket has greeted goes out on a fresh hello, as a widened actor list does; the
## same id again sends nothing. The epoch is stable across a dropped socket, so
## every reconnect hello names the same run. `ordinal` counts the runs that replaced
## an ended one in this process, so a fixed seed still names each of them apart.
func name_run(seed: int, ordinal: int = 0) -> String:
	if _buffer == null:
		_run_id = ""
		return ""
	var named := "%s:%d" % [_buffer.epoch(), seed]
	if ordinal > 0:
		named += ":%d" % ordinal
	var changed := named != _run_id
	_run_id = named
	if changed and _greeted:
		_enqueue_hello()
	return _run_id


## The inverse, called from `Arena.despawn_player` once a player has left. A list
## that only ever grows will, on a long-running listen server with connect and
## disconnect churn, cross `ContractLinkChecks.MAX_HELLO_ACTORS` — and an
## over-cap hello is rejected whole, so the stale entry costs every body still
## hosted rather than only itself. Idempotent; does not itself force a fresh
## hello, since nothing needs the oracle to re-send growth for a body that just
## left, and the next hello sent for any other reason already carries the
## pruned list.
func remove_hosted_actor(actor_id: String) -> void:
	_hosted_actors.erase(actor_id)
	_drop_placements(actor_id, "left")


func _process(delta: float) -> void:
	poll(delta)


## Split out of `_process` so a test can advance the connection deterministically
## rather than waiting on frames.
func poll(delta: float) -> void:
	if _buffer == null:
		return
	if _peer == null:
		_retry_in -= delta
		if _retry_in <= 0.0:
			_open()
		return

	_peer.poll()
	var state: int = _peer.get_ready_state()
	if state == WebSocketPeer.STATE_OPEN:
		_greet_once()
		while _peer.get_available_packet_count() > 0:
			receive_frame(_parse_packet(_peer.get_packet()))
		_flush()
		return
	if state == WebSocketPeer.STATE_CLOSED:
		_on_socket_lost()


## Applies one inbound frame. Public because that is what the socket read loop
## and a test that stands in for it are both doing.
##
## Every accepted frame other than an `ack` ends with a game-to-oracle `ack`
## reporting the inbound watermark just advanced to (mirroring the oracle's
## own event-ack): without it, `link_service.apply_ack` never fires
## mid-connection and a dispatched grant sits `pending` until the next
## reconnect's hello (Risk-1). Excluding `ack` mirrors the oracle's own
## dispatch, which never acks one — acking would ack-of-ack forever. The oracle
## does answer a game-sent `ack` with any offer it has ready (#609), and that
## answer is an `offer`, not an `ack`.
##
## A `grant` is also reported on (#786): this game declares `grant_report`, so
## the oracle settles a grant only on an `applied` report and never on an ack,
## which is a received watermark and covers a refused frame too. A grant frame
## that fails validation is reported `refused` (`frame_invalid`) before the
## return, when it still names a grant; the cumulative ack and `note_inbound`
## keep their old behavior, refusal included.
func receive_frame(frame: Variant) -> void:
	if typeof(frame) != TYPE_DICTIONARY:
		push_error("link: a frame that is not an object")
		return
	var errors: Array = ContractLoader.validate("link_message", frame)
	if not errors.is_empty():
		push_error("link: frame rejected: %s" % str(errors))
		_report_grant(frame, ContractLinkChecks.REASON_FRAME_INVALID)
		return
	_buffer.note_inbound(int(frame["seq"]))
	var payload: Dictionary = frame["payload"]
	match frame["type"]:
		ContractLinkChecks.TYPE_ACK:
			var watermark := int(payload["seq"])
			_buffer.ack(watermark)
			_settle_round_trips(watermark)
			_settle_bought_keeps(watermark)
		ContractLinkChecks.TYPE_HELLO:
			var watermark := int(payload["last_ack"])
			_buffer.ack(watermark)
			_settle_round_trips(watermark)
			_settle_bought_keeps(watermark)
			_emit_taunts(payload)
			# Already held to the contract by the validate() above.
			if payload.has("account"):
				account_received.emit(payload["account"])
			_capabilities.note_oracle_hello(payload)
		ContractLinkChecks.TYPE_GRANT:
			# Registered first, so the skill can fire the moment it is applied,
			# and on every frame that carries one, whatever `apply_grant` says: a
			# resend of a grant the ledger already holds heals a lost document.
			var registered := true
			if payload.has(ContractLinkChecks.GRANT_MOTIF_FIELD):
				registered = MotifCatalog.register_mined(
					payload[ContractLinkChecks.GRANT_MOTIF_FIELD]
				)
			var actor := str(payload["actor"])
			SkillLedger.apply_grant(
				actor, payload["skill"], payload.get(ContractLinkChecks.GRANT_RETIRES_FIELD, [])
			)
			# Read after the call, never off its return: `apply_grant` returns
			# false for an already-held skill too, which is an applied resend.
			var held := SkillLedger.has_skill_for(actor, str(payload["skill"]["id"]))
			_report_grant(frame, ContractLinkChecks.grant_refusal_reason(held, registered))
		ContractLinkChecks.TYPE_GRANT_REPORT:
			push_error("link: the oracle does not send grant reports")
		ContractLinkChecks.TYPE_PLACEMENT:
			push_error("link: the oracle does not send placements")
		ContractLinkChecks.TYPE_EVENT:
			push_error("link: the oracle does not send events")
		ContractLinkChecks.TYPE_DEATH:
			push_error("link: the oracle does not send deaths")
		ContractLinkChecks.TYPE_MEDITATE:
			push_error("link: the oracle does not send meditations")
		ContractLinkChecks.TYPE_DOWNED:
			push_error("link: the oracle does not send downed frames")
		ContractLinkChecks.TYPE_PANEL_RESOLVED:
			push_error("link: the oracle does not send panel resolutions")
		ContractLinkChecks.TYPE_REFRESH:
			refresh_requested.emit(int(payload["floor"]))
			# `actor` is guaranteed alongside `vitals`, `verbs`, `attributes`,
			# `slots` and `skills` alike by the schema's own dependentRequired,
			# already enforced by the validate() above.
			var landed := 0
			# Applied before the slots block, so `slots_received` subscribers read
			# the fresh ledger, as a grant applies its skill (#784).
			if payload.has(ContractLinkChecks.SKILLS_FIELD):
				landed = SkillLedger.apply_proficiencies(
					str(payload["actor"]), payload[ContractLinkChecks.SKILLS_FIELD]
				)
			if payload.has("vitals"):
				vitals_received.emit(str(payload["actor"]), payload["vitals"])
			if payload.has("verbs"):
				verbs_received.emit(str(payload["actor"]), payload["verbs"])
			if payload.has(ContractLinkChecks.ATTRIBUTES_FIELD):
				attributes_received.emit(
					str(payload["actor"]), payload[ContractLinkChecks.ATTRIBUTES_FIELD]
				)
			if (
				payload.has(ContractLinkChecks.ATTRIBUTES_FIELD)
				or payload.has(ContractAttributeChecks.PLACED_FIELD)
			):
				_emit_placed(
					str(payload["actor"]), payload.get(ContractAttributeChecks.PLACED_FIELD, {})
				)
			if payload.has(ContractLinkChecks.SLOTS_FIELD):
				var slots: Dictionary = payload[ContractLinkChecks.SLOTS_FIELD]
				# Reconciled first, so every subscriber reads the settled ledger.
				_reconcile_bought_keep(str(payload["actor"]), slots)
				slots_received.emit(str(payload["actor"]), slots)
			if payload.has(ContractSkillXpChecks.SKILL_XP_FIELD):
				skill_xp_received.emit(
					str(payload["actor"]), payload[ContractSkillXpChecks.SKILL_XP_FIELD]
				)
			# After every sibling application of this frame, so a death the
			# downed re-check causes lands on the settled ledger and slots.
			if landed > 0:
				proficiency_landed.emit(str(payload["actor"]), landed)
			_emit_taunts(payload)
		ContractLinkChecks.TYPE_OFFER:
			_emit_offer(payload)
		ContractLinkChecks.TYPE_OFFER_STATUS:
			_note_offer_status(payload)
	# Never ack an ack: the oracle's own dispatch never acks one either
	# (api/link.py), and doing so here would ack-of-ack every accepted frame.
	if frame["type"] != ContractLinkChecks.TYPE_ACK:
		_buffer.enqueue(ContractLinkChecks.TYPE_ACK, {"seq": _buffer.last_ack()})


## Enqueues the `grant_report` for one grant `frame` (#786): `refused` with
## `reason`, or `applied` when `reason` is empty. Only when this game declares
## `grant_report` and the frame names a grant; otherwise it does what it did
## before. Validated before it is enqueued, as `EventSink` validates its sinks:
## an off-contract report would close the socket with 1008 and, replayed by the
## buffer, close-loop the link. It replays after a drop until an ack covers it,
## ahead of the next hello, and needs no epoch: the oracle's matching is idempotent.
func _report_grant(frame: Variant, reason: String) -> void:
	if _buffer == null or not _capabilities.reports_grants():
		return
	var payload := ContractLinkChecks.grant_report_identity(frame)
	if payload.is_empty():
		return
	if reason.is_empty():
		payload["outcome"] = ContractLinkChecks.GRANT_REPORT_APPLIED
	else:
		payload["outcome"] = ContractLinkChecks.GRANT_REPORT_REFUSED
		payload["reason"] = reason
	var errors: Array = ContractLoader.validate(ContractLinkChecks.TYPE_GRANT_REPORT, payload)
	if not errors.is_empty():
		push_error("link: grant report rejected: %s" % str(errors))
		return
	_buffer.enqueue(ContractLinkChecks.TYPE_GRANT_REPORT, payload)


## Emits one body's placed layer unless its death is still unacked, which lifts the
## fence once an ack or a hello's `last_ack` covers the death frame.
func _emit_placed(actor: String, placed: Dictionary) -> void:
	if _death_fences.has(actor):
		var fence := int(_death_fences[actor])
		if _buffer.acked_through() < fence:
			print(fenced_log_line(actor, fence))
			return
		_death_fences.erase(actor)
	placed_received.emit(actor, placed)


static func fenced_log_line(actor: String, fence: int) -> String:
	return (
		"link: ignored a placed layer for %s: its death frame (seq %d) is not acked yet"
		% [actor, fence]
	)


## Drops `actor`'s buffered placements that no ack has covered: the body is gone
## (`reason` is `death` or `left`), and a placement for it would be applied to nothing
## or, worse, to a reborn body. Silent when there was nothing to drop.
func _drop_placements(actor: String, reason: String) -> void:
	if _buffer == null:
		return
	var dropped := _buffer.drop_pending(ContractLinkChecks.TYPE_PLACEMENT, actor)
	if dropped > 0:
		print(placements_dropped_log_line(dropped, actor, reason))


static func placements_dropped_log_line(count: int, actor: String, reason: String) -> String:
	return "link: dropped %d unacked placement frame(s) for %s (%s)" % [count, actor, reason]


## Each taunt names its own body, so neither frame that carries them has an
## `actor` beside the list. An absent list is the ordinary case: no taunt fired.
## The shape was already held to the contract by the validate() in
## `receive_frame`.
func _emit_taunts(payload: Dictionary) -> void:
	if not payload.has("taunts"):
		return
	for taunt: Dictionary in payload["taunts"]:
		taunt_received.emit(str(taunt["actor"]), taunt)


## An offer for an id nothing here asked for names no actor, so there is nobody
## to hand it to. Dropped quietly and counted rather than guessed at: the oracle
## can hand over an offer an earlier process of this game requested, which is
## expected, unlike an off-contract frame.
func _emit_offer(payload: Dictionary) -> void:
	var offer_id := str(payload["offer_id"])
	if not _offer_actors.has(offer_id):
		_unknown_offers_dropped += 1
		var note := "link: dropped offer %s: no request of this process names it (%d so far)"
		print(note % [offer_id, _unknown_offers_dropped])
		return
	# The answer supersedes where the offer stood.
	_offer_states.erase(offer_id)
	var entries := {}
	for key: String in [ContractLinkChecks.OFFER_EVOLVE_FIELD, ContractLinkChecks.OFFER_FUSE_FIELD]:
		if payload.has(key):
			entries[key] = payload[key]
	(
		offer_received
		. emit(
			offer_id,
			String(_offer_actors[offer_id]),
			payload["candidates"],
			bool(payload["exhausted"]),
			entries,
		)
	)


## Caches where one offer stands and relays it. A status for an id this process
## never minted (an earlier process asked, or it trails its own answer) is
## expected and dropped with no line and no count, unlike an unknown `offer`.
## `latency_ms` is validated by `receive_frame` and deliberately not read here:
## no decision reads it (D-WALL), and #729 is where a reader would land.
func _note_offer_status(payload: Dictionary) -> void:
	var offer_id := str(payload["offer_id"])
	if not _offer_actors.has(offer_id):
		return
	var state := str(payload["state"])
	_offer_states[offer_id] = state
	offer_status_received.emit(offer_id, String(_offer_actors[offer_id]), state)


## Ends one offer's correlation and whatever status it held.
func _forget_offer(offer_id: String) -> void:
	_offer_actors.erase(offer_id)
	_offer_states.erase(offer_id)


## A status is the oracle's last word on one connection; a new connection
## restates every offer still in flight on its first ack, so what is held and
## what is on screen is withdrawn rather than left to go stale. `_offer_actors`
## stays: an unacked request is replayed.
func _withdraw_offer_states() -> void:
	var withdrawn: Array = _offer_states.keys()
	_offer_states.clear()
	for offer_id: String in withdrawn:
		offer_status_received.emit(offer_id, String(_offer_actors.get(offer_id, "")), "")


func _open() -> void:
	_peer = peer_factory.call()
	_greeted = false
	_capabilities.reset()
	var headers := PackedStringArray()
	if not _token.is_empty():
		headers.append("%s: %s" % [TOKEN_HEADER, _token])
	_peer.handshake_headers = headers
	var url := link_url(_base_url, _world)
	if _peer.connect_to_url(url) != OK:
		push_error("link: cannot reach %s" % url)
		_peer = null
		_schedule_retry()


func _greet_once() -> void:
	if _greeted:
		return
	_greeted = true
	_backoff = BACKOFF_START_S
	_enqueue_hello()


func _enqueue_hello() -> void:
	var hello := _hello_payload()
	print(hello_log_line(hello))
	_buffer.enqueue(ContractLinkChecks.TYPE_HELLO, hello)


## `actors` and `run` only when there is one: absent or empty asks for no resend
## and names no run, and the contract treats absence as exactly that, so the
## narrower frame is the honest one. `capabilities` always: what this game can
## read (RFC 0012 proposal), and the field that earns the oracle's own list.
func _hello_payload() -> Dictionary:
	var hello: Dictionary = {"world": _world, "last_ack": _buffer.last_ack()}
	if not _hosted_actors.is_empty():
		hello["actors"] = _hosted_actors.duplicate()
	if not _run_id.is_empty():
		hello["run"] = _run_id
	hello["capabilities"] = _capabilities.hello_field()
	return hello


## Writes every untransmitted frame, oldest first. A frame the oracle on this
## socket has not said it reads (`LinkCapabilities.REQUIRES`) is skipped, not
## written, and counted as covered so later flushes pass it; a cumulative ack for
## any later frame prunes it. That includes a `world_shaped` buffered before the
## oracle's hello and one replayed on a reconnect ahead of the new hello: it is a
## report, not state, so it is lost rather than deferred — deferring would stall
## the game's own hello queued behind the replay. The skip is printed once per
## seq, kept in `LinkCapabilities` rather than tied to `highest`, so a flush cut
## short by a failed write does not print it again.
func _flush() -> void:
	var highest := 0
	for envelope in _buffer.untransmitted():
		if not _capabilities.permits(String(envelope["type"])):
			if _capabilities.note_withheld(int(envelope["seq"])):
				print(withheld_log_line(envelope))
			highest = envelope["seq"]
			continue
		if _peer.send_text(JSON.stringify(envelope)) != OK:
			push_error("link: send failed at seq %d" % envelope["seq"])
			return
		if envelope["type"] == ContractLinkChecks.TYPE_EVENT:
			# wall-clock: round-trip (D-AUTH)
			_event_sent_at_ms[int(envelope["seq"])] = Time.get_ticks_msec()
		highest = envelope["seq"]
	if highest > 0:
		_buffer.mark_transmitted(highest)


## Round trip for every outbound event seq an ack/hello watermark now covers.
func _settle_round_trips(watermark: int) -> void:
	for seq in _event_sent_at_ms.keys().duplicate():
		if seq <= watermark:
			# wall-clock: round-trip (D-AUTH)
			var rtt: int = Time.get_ticks_msec() - _event_sent_at_ms[seq]
			_round_trips.append(rtt)
			print("link: event seq %d round trip %dms" % [seq, rtt])
			_event_sent_at_ms.erase(seq)


## The oracle sends its ack only once the death is applied, and its dispatch is
## sequential, so a watermark covering a bought death's seq means any refresh
## read after it was generated after that death.
func _settle_bought_keeps(watermark: int) -> void:
	for record: Dictionary in _bought_keeps.values():
		if int(record["seq"]) <= watermark:
			record["acked"] = true


## Trims the ledger to the oracle's answer only on an exact match: a record for
## this body, already acked. Anything else prunes nothing and leaves the record,
## so a miss keeps a skill rather than losing one.
func _reconcile_bought_keep(actor: String, slots: Dictionary) -> void:
	var record: Dictionary = _bought_keeps.get(actor, {})
	if record.is_empty() or not bool(record["acked"]):
		return
	_bought_keeps.erase(actor)
	SkillLedger.trim_keep(actor, record["named"], int(slots[ContractLinkChecks.SLOTS_HELD_FIELD]))


func _median_round_trip_ms() -> float:
	var sorted_values: Array = _round_trips.duplicate()
	sorted_values.sort()
	var mid := sorted_values.size() / 2
	if sorted_values.size() % 2 == 0:
		return float(sorted_values[mid - 1] + sorted_values[mid]) / 2.0
	return float(sorted_values[mid])


func _on_socket_lost() -> void:
	_peer = null
	_greeted = false
	_capabilities.reset()
	# Everything unacked becomes untransmitted again, so the reconnect replays
	# it. The outbound seq deliberately does not move.
	_buffer.on_disconnected()
	_withdraw_offer_states()
	_schedule_retry()


func _schedule_retry() -> void:
	_retry_in = _backoff
	_backoff = minf(_backoff * 2.0, BACKOFF_MAX_S)


func _parse_packet(packet: PackedByteArray) -> Variant:
	return JSON.parse_string(packet.get_string_from_utf8())


func _on_event_submitted(event: Dictionary) -> void:
	if _buffer == null:
		return
	_buffer.enqueue(ContractLinkChecks.TYPE_EVENT, event)


## Buffered exactly like an event, so a death reported while the socket is down
## is replayed on reconnect rather than lost — the floor would otherwise keep a
## corpse's persona forever.
func _on_death_submitted(payload: Dictionary) -> void:
	if _buffer == null:
		return
	var actor := str(payload.get("actor", ""))
	_drop_placements(actor, "death")
	var envelope := _buffer.enqueue(ContractLinkChecks.TYPE_DEATH, _with_epoch(payload))
	# The fence covers the whole gap to the death's ack (RFC 0017 B2).
	_death_fences[actor] = int(envelope["seq"])
	_note_bought_keep(actor, int(envelope["seq"]), payload)


## Buffered like the death it may precede, so the pair keeps its stream order
## across a reconnect.
func _on_downed_submitted(payload: Dictionary) -> void:
	if _buffer == null:
		return
	_buffer.enqueue(ContractLinkChecks.TYPE_DOWNED, payload)


## Buffered like the downing it follows, so a downed body's frames keep their
## stream order — downed, each panel option, then any death — across a reconnect.
func _on_panel_resolved_submitted(payload: Dictionary) -> void:
	if _buffer == null:
		return
	_buffer.enqueue(ContractLinkChecks.TYPE_PANEL_RESOLVED, _with_epoch(payload))


## The two frames the oracle dedups by replay key carry this process's link
## epoch (#335), so a restarted game — whose seq starts back at 1 — is never
## taken for a resend. The epoch rides the payload itself, so a resend carries
## the identical value whichever connection or hello it lands after. Stamped on
## a duplicate: every other `death_submitted` / `panel_resolved_submitted`
## listener sees the frame exactly as the game reported it.
func _with_epoch(payload: Dictionary) -> Dictionary:
	var stamped := payload.duplicate()
	stamped["epoch"] = _buffer.epoch()
	return stamped


## A body's newest death supersedes whatever it had on record, so a stale record
## can never trim a skill granted since (A5). Only a death that bought a slot has
## an answer worth waiting for (D-ASK: bots and scripted bodies never buy).
func _note_bought_keep(actor: String, seq: int, payload: Dictionary) -> void:
	_bought_keeps.erase(actor)
	if actor.is_empty() or payload.get(ContractLinkChecks.BOUGHT_SLOT_FIELD, false) != true:
		return
	_bought_keeps[actor] = {
		"seq": seq,
		"named": PackedStringArray(payload.get(ContractLinkChecks.KEPT_SKILLS_FIELD, [])),
		"acked": false,
	}


## Buffered like a death, and for the weaker version of the same reason: nothing
## downstream acts on a meditation yet, but a frame dropped because the socket
## happened to be down is a gap in the record the oracle reads the run from.
func _on_meditate_submitted(payload: Dictionary) -> void:
	if _buffer == null:
		return
	_buffer.enqueue(ContractLinkChecks.TYPE_MEDITATE, payload)


## Buffered like a death, and stamped with this process's epoch for a death's
## reason (#335): a return ends a body's run alive (D-RETURN, RFC 0008 B3), and
## the oracle dedups it by the same replay key.
func _on_returned_submitted(payload: Dictionary) -> void:
	if _buffer == null:
		return
	_buffer.enqueue(ContractLinkChecks.TYPE_RETURNED, _with_epoch(payload))


## Buffered like a death, for a death's reason (#335): the oracle closes a run at
## most once, and the epoch makes a resend the identical frame (D-RUN, RFC 0010 B1).
func _on_run_ended_submitted(payload: Dictionary) -> void:
	if _buffer == null:
		return
	_buffer.enqueue(ContractLinkChecks.TYPE_RUN_ENDED, _with_epoch(payload))


## Buffered like a death and stamped with this process's epoch (#335), so the
## oracle's fold of a `shape` effect's cells into the run record (RFC 0012 A8,
## an RFC 0012 proposal) is idempotent across a resend. A report, not a frame
## that closes a run, so it is not in `TERMINAL_FRAME_TYPES`; whether it is
## written at all is the capability gate's (`_flush`).
func _on_world_shaped_submitted(payload: Dictionary) -> void:
	if _buffer == null:
		return
	_buffer.enqueue(ContractLinkChecks.TYPE_WORLD_SHAPED, _with_epoch(payload))
