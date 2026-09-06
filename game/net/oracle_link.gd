extends Node

## The game's half of C1's link: events up, grants back down (RFC 0001 C1).
##
## Only the authority ever opens one (D-AUTH) — a joining peer receives skills
## by replication through `SkillLedger`, not over its own socket — and with no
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

const BACKOFF_START_S := 0.5
const BACKOFF_MAX_S := 8.0
const TOKEN_HEADER := "X-Isekai-Token"

var peer_factory: Callable = default_peer_factory()

var _base_url := ""
var _world := ""
var _token := ""
var _buffer: LinkBuffer = null
var _peer: Variant = null
var _greeted := false
var _backoff := BACKOFF_START_S
var _retry_in := 0.0


## The real socket, wrapped so a test can swap it and put the default back.
static func default_peer_factory() -> Callable:
	return func() -> Variant: return WebSocketPeer.new()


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


## Same argument order as `FloorLoader.configure`, and pointed at the same
## oracle: an empty base URL is the offline sandbox and opens nothing.
func configure(base_url: String, world: String, token: String) -> void:
	shutdown()
	_base_url = base_url.strip_edges()
	_world = world
	_token = token
	if _base_url.is_empty():
		return
	_buffer = LinkBuffer.new()
	_open()


func shutdown() -> void:
	if _peer != null:
		_peer.close()
	_peer = null
	_buffer = null
	_greeted = false
	_backoff = BACKOFF_START_S
	_retry_in = 0.0


func is_active() -> bool:
	return _buffer != null


func buffer() -> LinkBuffer:
	return _buffer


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
func receive_frame(frame: Variant) -> void:
	if typeof(frame) != TYPE_DICTIONARY:
		push_error("link: a frame that is not an object")
		return
	var errors: Array = ContractLoader.validate("link_message", frame)
	if not errors.is_empty():
		push_error("link: frame rejected: %s" % str(errors))
		return
	_buffer.note_inbound(int(frame["seq"]))
	var payload: Dictionary = frame["payload"]
	match frame["type"]:
		"ack":
			_buffer.ack(int(payload["seq"]))
		"hello":
			_buffer.ack(int(payload["last_ack"]))
		"grant":
			SkillLedger.apply_grant(str(payload["actor"]), payload["skill"])
		"event":
			push_error("link: the oracle does not send events")


func _open() -> void:
	_peer = peer_factory.call()
	_greeted = false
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
	_buffer.enqueue("hello", {"world": _world, "last_ack": _buffer.last_ack()})


func _flush() -> void:
	var highest := 0
	for envelope in _buffer.untransmitted():
		if _peer.send_text(JSON.stringify(envelope)) != OK:
			push_error("link: send failed at seq %d" % envelope["seq"])
			return
		highest = envelope["seq"]
	if highest > 0:
		_buffer.mark_transmitted(highest)


func _on_socket_lost() -> void:
	_peer = null
	_greeted = false
	# Everything unacked becomes untransmitted again, so the reconnect replays
	# it. The outbound seq deliberately does not move.
	_buffer.on_disconnected()
	_schedule_retry()


func _schedule_retry() -> void:
	_retry_in = _backoff
	_backoff = minf(_backoff * 2.0, BACKOFF_MAX_S)


func _parse_packet(packet: PackedByteArray) -> Variant:
	return JSON.parse_string(packet.get_string_from_utf8())


func _on_event_submitted(event: Dictionary) -> void:
	if _buffer == null:
		return
	_buffer.enqueue("event", event)
