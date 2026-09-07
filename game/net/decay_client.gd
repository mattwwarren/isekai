class_name DecayClient
extends Node

## The oracle half of a death (D-DEATH): what the death cost, and where the
## player decided it lands.
##
## Shaped after `FloorLoader`, deliberately — same `configure()`, same in-flight
## guard, same `ContractLoader.validate` gate before anything downstream sees a
## document, and the same reason for being a plain child of `arena.tscn` rather
## than an autoload: reaching the oracle is a side effect of playing, and CI's
## other headless `-s` scripts must not pay for it.
##
## With no oracle configured — the offline sandbox, which is the ordinary way
## this game is run and the only way its suites run it — every call here is
## skipped with one warning, the same best-effort shape
## `FloorLoader.notify_entered` already uses. A death still drops a body and
## still sends the player home; there is simply no debt to answer.

## A validated `decay_debt`. The only way a debt reaches `Arena`.
signal debt_received(doc: Dictionary)
## Transport, status, parse, or validation — every failure arrives here.
signal request_failed(reason: String)

const AUTH_HEADER := "X-Isekai-Token"
const CONTENT_TYPE_HEADER := "Content-Type: application/json"
const HTTP_OK := 200

## How many calls were dropped for want of an oracle. A counter rather than only
## a `push_warning`, because "logged once" is the assertion the offline suite
## makes and a warning is not something a headless run can read back.
var unconfigured_skips := 0

var _warned_unconfigured := false

var _oracle_base_url := ""
var _world_id := ""
var _oracle_token := ""
var _http: HTTPRequest = null
var _pending_actor := ""
var _in_flight := false


func _ready() -> void:
	_http = HTTPRequest.new()
	_http.name = "HTTPRequest"
	add_child(_http)
	_http.request_completed.connect(_on_request_completed)


## Called once at startup by `GameBootstrap`, from the same launch args
## `FloorLoader` is configured with — one oracle, one world, one token.
func configure(oracle_base_url: String, world_id: String, oracle_token: String) -> void:
	_oracle_base_url = oracle_base_url
	_world_id = world_id
	_oracle_token = oracle_token


## `POST /worlds/{world}/actors/{actor}/deaths` — the death just resolved, so the
## oracle states what it costs. The newest death is the one that matters: a
## second call cancels a request still in flight, for the reason
## `FloorLoader.load_floor` states.
func record_death(actor: String, floor: int) -> void:
	if _oracle_base_url.is_empty():
		_skip("no oracle configured, skipping %s's death debt" % actor)
		return
	if _in_flight:
		_http.cancel_request()
		_in_flight = false
	_pending_actor = actor
	var error := _http.request(
		deaths_url(_oracle_base_url, _world_id, actor),
		_json_headers(_oracle_token),
		HTTPClient.METHOD_POST,
		JSON.stringify({"floor": floor})
	)
	if error != OK:
		_fail("cannot reach the oracle for %s's death (%d)" % [actor, error])
		return
	_in_flight = true


## `POST /worlds/{world}/actors/{actor}/decay` — the player's answer. Best effort
## by design, on its own request so it cannot cancel a debt still arriving: the
## debt is never actually lost, since the oracle keeps accumulating it and would
## simply present it again on the next death.
func send_distribution(distribution: Dictionary) -> void:
	var actor := String(distribution.get("actor", ""))
	if _oracle_base_url.is_empty():
		_skip("no oracle configured, dropping %s's distribution" % actor)
		return
	var errors := ContractLoader.validate("decay_distribution", distribution)
	if not errors.is_empty():
		_fail("%s's distribution violates the contract: %s" % [actor, errors[0]])
		return
	var sender := HTTPRequest.new()
	sender.name = "DistributionRequest"
	add_child(sender)
	sender.request_completed.connect(
		func(_result: int, code: int, _headers: PackedStringArray, _body: PackedByteArray) -> void:
			if code != HTTPClient.RESPONSE_NO_CONTENT:
				push_warning("decay: oracle did not accept %s's distribution: %d" % [actor, code])
			sender.queue_free()
	)
	var sent := sender.request(
		decay_url(_oracle_base_url, _world_id, actor),
		_json_headers(_oracle_token),
		HTTPClient.METHOD_POST,
		JSON.stringify(distribution)
	)
	if sent != OK:
		push_warning("decay: could not send %s's distribution" % actor)
		sender.queue_free()


## Pure, so the oracle path's request shape is assertable without binding a
## socket — the same split `FloorLoader.floor_url` already uses.
static func deaths_url(base_url: String, world: String, actor: String) -> String:
	return "%s/deaths" % actor_url(base_url, world, actor)


static func decay_url(base_url: String, world: String, actor: String) -> String:
	return "%s/decay" % actor_url(base_url, world, actor)


## An actor id carries a colon (`player:1`), which would otherwise arrive at the
## oracle as two path segments and match neither route.
static func actor_url(base_url: String, world: String, actor: String) -> String:
	return "%s/worlds/%s/actors/%s" % [base_url.rstrip("/"), world, actor.uri_encode()]


## No token means no header at all, matching the oracle's own semantics for an
## empty `ORACLE_TOKEN`.
static func build_headers(token: String) -> PackedStringArray:
	if token.is_empty():
		return PackedStringArray()
	return PackedStringArray(["%s: %s" % [AUTH_HEADER, token]])


## Both routes take a JSON body, which `build_headers` deliberately knows nothing
## about: that one is the shared-secret shape the floor client also asserts on.
static func _json_headers(token: String) -> PackedStringArray:
	var headers := build_headers(token)
	headers.append(CONTENT_TYPE_HEADER)
	return headers


func _on_request_completed(
	result: int, code: int, _headers: PackedStringArray, body: PackedByteArray
) -> void:
	_in_flight = false
	var actor := _pending_actor
	_pending_actor = ""
	if result != HTTPRequest.RESULT_SUCCESS:
		_fail("oracle unreachable for %s's death (%d)" % [actor, result])
		return
	if code != HTTP_OK:
		_fail("oracle answered %d for %s's death" % [code, actor])
		return
	_accept(JSON.parse_string(body.get_string_from_utf8()), actor)


func _accept(parsed: Variant, actor: String) -> void:
	if not parsed is Dictionary:
		_fail("%s's debt is not a decay document" % actor)
		return
	var errors := ContractLoader.validate("decay_debt", parsed)
	if not errors.is_empty():
		_fail("%s's debt violates the contract: %s" % [actor, errors[0]])
		return
	debt_received.emit(parsed as Dictionary)


## Counted every time, said once. Running with no oracle is the ordinary offline
## sandbox rather than a fault, so a warning per death would bury the log the
## first real failure needs to be visible in.
func _skip(reason: String) -> void:
	unconfigured_skips += 1
	if _warned_unconfigured:
		return
	_warned_unconfigured = true
	push_warning("decay: %s" % reason)


func _fail(reason: String) -> void:
	push_warning("decay: %s" % reason)
	request_failed.emit(reason)
