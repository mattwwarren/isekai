class_name ConversationClient
extends Node

## The HTTP half of an NPC conversation. Only the authority owns a useful
## request here; remote players ask the authority over Arena's RPC and receive
## the validated answer back through the same path.

signal conversation_completed(request_id: String, document: Dictionary, reason: String)

const CONTENT_TYPE_HEADER := "Content-Type: application/json"

## The longest one conversation request may wait for an answer (D-AUTH, D-WALL).
## A turn is a model call, not a database read: measured turns run 1-36 s
## (`docs/evaluations/2026-09-19-llm.md`), the model-call slots are shared with
## invention jobs, and the oracle states no bound of its own, so without this a
## stalled host would hold the panel forever. A timed-out request completes with
## `RESULT_TIMEOUT` and a reason on screen. Tuning, not contract.
## wall-clock: round-trip (D-AUTH)
const ORACLE_CONVERSATION_TIMEOUT_S := 60.0
const TIMEOUT_REASON_FORMAT := "The server did not answer within %d seconds. Try again."

## Applied to every request this node makes. Public only so a test can shorten it.
var request_timeout_s := ORACLE_CONVERSATION_TIMEOUT_S

var _oracle_base_url := ""
var _world_id := ""
var _oracle_token := ""
var _pending: Dictionary = {}


func configure(oracle_base_url: String, world_id: String, oracle_token: String) -> void:
	_oracle_base_url = oracle_base_url
	_world_id = world_id
	_oracle_token = oracle_token


func is_configured() -> bool:
	return not _oracle_base_url.is_empty() and not _world_id.is_empty()


func request(request_id: String, payload: Dictionary) -> bool:
	if not is_configured() or request_id.is_empty() or _pending.has(request_id):
		return false
	var http := HTTPRequest.new()
	http.name = "ConversationRequest"
	add_child(http)
	_pending[request_id] = http
	http.request_completed.connect(
		func(result: int, code: int, headers: PackedStringArray, body: PackedByteArray) -> void:
			_on_request_completed(request_id, http, result, code, headers, body)
	)
	# wall-clock: round-trip (D-AUTH)
	http.timeout = request_timeout_s
	var error := http.request(
		conversation_url(_oracle_base_url, _world_id),
		_json_headers(_oracle_token),
		HTTPClient.METHOD_POST,
		JSON.stringify(payload)
	)
	if error != OK:
		_pending.erase(request_id)
		http.queue_free()
		conversation_completed.emit(request_id, {}, "could not reach the server (%d)" % error)
		return false
	return true


func cancel(request_id: String) -> void:
	var request: Variant = _pending.get(request_id)
	if request is HTTPRequest:
		_pending.erase(request_id)
		(request as HTTPRequest).cancel_request()
		(request as HTTPRequest).queue_free()


func cancel_all() -> void:
	for request_id: String in _pending.keys():
		cancel(request_id)


## Pure so the wire path is assertable without a socket.
static func conversation_url(base_url: String, world: String) -> String:
	return "%s/worlds/%s/conversations" % [base_url.rstrip("/"), world]


static func _json_headers(token: String) -> PackedStringArray:
	var headers := OracleHttp.build_headers(token)
	headers.append(CONTENT_TYPE_HEADER)
	return headers


func _on_request_completed(
	request_id: String,
	http: HTTPRequest,
	result: int,
	code: int,
	_headers: PackedStringArray,
	body: PackedByteArray
) -> void:
	if _pending.get(request_id) != http:
		return
	_pending.erase(request_id)
	http.queue_free()
	if result != HTTPRequest.RESULT_SUCCESS:
		var reason := "The server could not be reached (%d)" % result
		if result == HTTPRequest.RESULT_TIMEOUT:
			# `ceili` so a shortened test timeout never reads "0 seconds".
			reason = TIMEOUT_REASON_FORMAT % ceili(request_timeout_s)
		conversation_completed.emit(request_id, {}, reason)
		return
	if code != OracleHttp.HTTP_OK:
		var parsed_error: Variant = JSON.parse_string(body.get_string_from_utf8())
		var detail := "The server answered %d" % code
		if parsed_error is Dictionary and not String(parsed_error.get("detail", "")).is_empty():
			detail = String(parsed_error["detail"])
		conversation_completed.emit(request_id, {}, detail)
		return
	var parsed: Variant = JSON.parse_string(body.get_string_from_utf8())
	if not parsed is Dictionary:
		conversation_completed.emit(
			request_id, {}, "The server returned an invalid conversation document"
		)
		return
	var document := parsed as Dictionary
	if String(document.get("response", "")).strip_edges().is_empty():
		conversation_completed.emit(request_id, {}, "The server returned an empty NPC response")
		return
	conversation_completed.emit(request_id, document, "")
