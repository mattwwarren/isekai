class_name FloorLoader
extends Node

## Where a floor document comes from. Two sources, one signal: the oracle over
## HTTP when one is configured, and `res://floors/local` when none is — the
## offline sandbox has to stay playable with no Python process anywhere near it.
## Deliberately a plain child node of `arena.tscn` rather than an autoload, the
## same reasoning `GameBootstrap` states: reaching the network is a side effect
## of playing, and CI's other headless `-s` scripts must not pay for it.
##
## Whichever source answers, the document goes through `ContractLoader.validate`
## before anything downstream sees it. A floor the contract rejects is a floor
## the oracle and the game disagree about, and building it anyway would put that
## disagreement on screen instead of in an error.

## The parsed, validated document. The only way a floor reaches `Arena`.
signal floor_loaded(doc: Dictionary)
## Parse, transport, status, or validation — every failure arrives here, with a
## reason meant to be read on screen rather than only in a log.
signal floor_load_failed(reason: String)

const LOCAL_FLOOR_PATH := "res://floors/local/floor_%d.json"
## How deep the bundled sandbox goes. Descending past it is a dead end, which is
## a floor load failure like any other rather than a special case.
const LOCAL_FLOOR_COUNT := 3
const AUTH_HEADER := "X-Isekai-Token"
const HTTP_OK := 200

var _oracle_base_url := ""
var _world_id := ""
var _oracle_token := ""
var _http: HTTPRequest = null
var _pending_floor := -1
var _in_flight := false


func _ready() -> void:
	_http = HTTPRequest.new()
	_http.name = "HTTPRequest"
	add_child(_http)
	_http.request_completed.connect(_on_request_completed)


## Called once at startup by `GameBootstrap`, from the launch args. An empty
## base URL is the offline sandbox; an empty token matches the oracle's own
## "the check is disabled" default rather than sending a header it would reject.
func configure(oracle_base_url: String, world_id: String, oracle_token: String) -> void:
	_oracle_base_url = oracle_base_url
	_world_id = world_id
	_oracle_token = oracle_token


## The newest floor asked for is the one that gets loaded. A second call while a
## request is still in flight cancels that one first: `_pending_floor` only ever
## held the latest anyway, so the older answer is one nobody is waiting on — and
## reusing a busy `HTTPRequest` without cancelling makes `request()` return
## `ERR_BUSY`, which would be reported on screen as a floor that could not be
## reached when nothing was ever wrong with the transport.
func load_floor(floor: int) -> void:
	if _oracle_base_url.is_empty():
		_load_local(floor)
		return
	if _in_flight:
		_http.cancel_request()
		_in_flight = false
	_pending_floor = floor
	var error := _http.request(
		floor_url(_oracle_base_url, _world_id, floor), build_headers(_oracle_token)
	)
	if error != OK:
		_fail("cannot reach the oracle for floor %d (%d)" % [floor, error])
		return
	_in_flight = true


## `POST /worlds/{world}/floors/{floor}/entered` — the floor the player just
## arrived on, so the oracle generates the next one while it is being played.
## Best effort by design: a floor already on screen must not be taken down by a
## pre-generation request that did not land.
func notify_entered(floor: int) -> void:
	if _oracle_base_url.is_empty():
		return
	var entered := HTTPRequest.new()
	entered.name = "EnteredRequest"
	add_child(entered)
	entered.request_completed.connect(
		func(_result: int, code: int, _headers: PackedStringArray, _body: PackedByteArray) -> void:
			if code != HTTPClient.RESPONSE_ACCEPTED:
				push_warning("floors: oracle did not accept entered(%d): %d" % [floor, code])
			entered.queue_free()
	)
	var url := "%s/entered" % floor_url(_oracle_base_url, _world_id, floor)
	if entered.request(url, build_headers(_oracle_token), HTTPClient.METHOD_POST) != OK:
		push_warning("floors: could not send entered(%d)" % floor)
		entered.queue_free()


## Pure, so the oracle path's request shape is assertable without binding a
## socket — the same split `GameBootstrap._parse_endpoint` already uses.
static func floor_url(base_url: String, world: String, floor: int) -> String:
	return "%s/worlds/%s/floors/%d" % [base_url.rstrip("/"), world, floor]


## No token means no header at all, matching the oracle's own semantics for an
## empty `ORACLE_TOKEN`.
static func build_headers(token: String) -> PackedStringArray:
	if token.is_empty():
		return PackedStringArray()
	return PackedStringArray(["%s: %s" % [AUTH_HEADER, token]])


func _load_local(floor: int) -> void:
	var path := LOCAL_FLOOR_PATH % floor
	if not FileAccess.file_exists(path):
		_fail("no floor %d in the offline sandbox" % floor)
		return
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		_fail("cannot read %s" % path)
		return
	_accept(JSON.parse_string(file.get_as_text()), path)


func _on_request_completed(
	result: int, code: int, _headers: PackedStringArray, body: PackedByteArray
) -> void:
	_in_flight = false
	var floor := _pending_floor
	_pending_floor = -1
	if result != HTTPRequest.RESULT_SUCCESS:
		_fail("oracle unreachable for floor %d (%d)" % [floor, result])
		return
	if code != HTTP_OK:
		_fail("oracle answered %d for floor %d" % [code, floor])
		return
	_accept(JSON.parse_string(body.get_string_from_utf8()), "floor %d" % floor)


func _accept(parsed: Variant, source: String) -> void:
	if not parsed is Dictionary:
		_fail("%s is not a floor document" % source)
		return
	var errors := ContractLoader.validate("floor", parsed)
	if not errors.is_empty():
		_fail("%s violates the floor contract: %s" % [source, errors[0]])
		return
	floor_loaded.emit(parsed as Dictionary)


func _fail(reason: String) -> void:
	push_warning("floors: %s" % reason)
	floor_load_failed.emit(reason)
