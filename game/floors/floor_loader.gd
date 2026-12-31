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
## The same document, re-read because the oracle said it moved (C4). A second
## signal rather than a second `floor_loaded`: rebuilding the floor would tear
## down every body standing on it, and a refresh exists precisely to avoid that.
signal refresh_loaded(doc: Dictionary)

const LOCAL_FLOOR_PATH := "res://floors/local/floor_%d.json"
## The bundled fixtures cover the opening beats. Deeper offline floors are
## generated from the same deterministic run seed, down to the false bottom,
## floor ten (D-BOTTOM): the offline mirror ends there, and the full descent is
## the oracle's. Live runs still use the oracle for every floor.
const LOCAL_FLOOR_COUNT := 3
const LOCAL_GENERATED_FLOOR_MAX := LocalFloorGenerator.BOSS_FLOOR_INTERVAL
## Shown on the arena's `FloorError` label for an offline floor past the cap
## (`--floor=11` and up): the floor asked for, then the cap.
const OFFLINE_PAST_CAP_FORMAT := (
	"offline floor %d is past floor %d;" + " the full descent is played online"
)
## Oracle startup and a game launch are often racing each other. Retry only
## transport/server failures; a malformed or contract-invalid document is a
## real deployment error and must still fail immediately. Five attempts at one
## second keeps the first floor from freezing the run because uvicorn needed a
## moment to bind, without hiding a dead Oracle forever.
const ORACLE_LOAD_RETRY_COUNT := 5
const ORACLE_LOAD_RETRY_DELAY_S := 1.0

## The longest one oracle request may wait for an answer (D-AUTH, D-JOIN). The
## floor route is a database read, so five seconds matches the oracle's own
## outbound `http_client` bound. A timed-out request completes with
## `RESULT_TIMEOUT` and takes the retry path above, so the stated maximum wait
## for a floor is 5 attempts x 5 s + 4 gaps x 1 s = about 29 s, after which the
## arena shows its `FloorError` label. Tuning, not contract.
## wall-clock: round-trip (D-AUTH)
const ORACLE_LOAD_TIMEOUT_S := 5.0

## Applied to every request this node makes. Public only so a test can shorten it.
var request_timeout_s := ORACLE_LOAD_TIMEOUT_S
## The offline mirror's memory of the last wiped run (RFC 0010 D-MEMORY), read into every offline
## floor by `RecordRumors.overlay`. Null unless `GameBootstrap` armed one on a
## real offline launch; null and an unarmed record both leave floors untouched.
var local_record: LocalRecord = null

var _oracle_base_url := ""
var _world_id := ""
var _oracle_token := ""
var _local_seed := 0
var _spawn_attributes := false
var _http: HTTPRequest = null
var _pending_floor := -1
var _in_flight := false
var _load_attempt := 0
var _retry_floor := -1
var _retry_remaining_s := 0.0
## A request node of its own, so a refresh cannot cancel a full floor load in
## flight (`load_floor` cancels `_http` on every call). The two answer different
## signals and must not be able to consume each other's reply.
var _refresh_http: HTTPRequest = null
var _pending_refresh_floor := -1


func _ready() -> void:
	_http = HTTPRequest.new()
	_http.name = "HTTPRequest"
	add_child(_http)
	_http.request_completed.connect(_on_request_completed)
	set_process(true)


func _process(delta: float) -> void:
	if _retry_floor < 0 or _in_flight:
		return
	_retry_remaining_s -= maxf(0.0, delta)
	if _retry_remaining_s > 0.0:
		return
	var floor := _retry_floor
	_retry_floor = -1
	_request_floor(floor)


## No oracle is configured: floors come from `res://floors/local` and the
## generator, to floor ten. The one offline predicate; `RunBottom._ask` reads it
## on the authority and replicates the answer (D-JOIN).
func is_offline() -> bool:
	return _oracle_base_url.is_empty()


## Called once at startup by `GameBootstrap`, from the launch args. An empty
## base URL is the offline sandbox; an empty token matches the oracle's own
## "the check is disabled" default rather than sending a header it would reject.
## `spawn_attributes` is `--spawn-attributes` (RFC 0012 B3, default off): only with
## it on does the offline generator derive the block a hostile's points are bought
## onto, `resist`, `blow_type` and the boss's block; off, the points are bought onto
## a neutral block. Bundled floors and the oracle's are as served. Every call
## re-assigns it, so nothing is sticky.
func configure(
	oracle_base_url: String,
	world_id: String,
	oracle_token: String,
	local_seed: int = 0,
	spawn_attributes: bool = false
) -> void:
	_oracle_base_url = oracle_base_url
	_world_id = world_id
	_oracle_token = oracle_token
	_local_seed = local_seed
	_spawn_attributes = spawn_attributes


## The next run on the same host (`RunRestart`): its own seed for the generated
## floors, the offline record reread so it starts from what the last run wrote,
## and no refresh of the old run's floor zero left to land on the new one.
## `load_floor` cancels an old load itself.
func reset_for_new_run(local_seed: int) -> void:
	_local_seed = local_seed
	if local_record != null:
		local_record = LocalRecord.open(local_record.path)
	if _pending_refresh_floor >= 0:
		_refresh_http.cancel_request()
		_pending_refresh_floor = -1


## The newest floor asked for is the one that gets loaded. A second call while a
## request is still in flight cancels that one first: `_pending_floor` only ever
## held the latest anyway, so the older answer is one nobody is waiting on — and
## reusing a busy `HTTPRequest` without cancelling makes `request()` return
## `ERR_BUSY`, which would be reported on screen as a floor that could not be
## reached when nothing was ever wrong with the transport.
func load_floor(floor: int) -> void:
	_retry_floor = -1
	_retry_remaining_s = 0.0
	_load_attempt = 0
	if _oracle_base_url.is_empty():
		_pending_floor = -1
		_load_local(floor)
		return
	if _in_flight:
		_http.cancel_request()
		_in_flight = false
	_pending_floor = floor
	_request_floor(floor)


func _request_floor(floor: int) -> void:
	if floor != _pending_floor:
		return
	_load_attempt += 1
	# wall-clock: round-trip (D-AUTH)
	_http.timeout = request_timeout_s
	var error := _http.request(
		floor_url(_oracle_base_url, _world_id, floor), OracleHttp.build_headers(_oracle_token)
	)
	if error != OK:
		_retry_or_fail(floor, "cannot reach the server for floor %d (%d)" % [floor, error], true)
		return
	_in_flight = true


## Re-reads a floor the oracle says has changed. Silent in the offline sandbox
## and silent on failure: the floor already on screen is still playable, and a
## refresh that did not land costs one stale persona until the next one — which
## is a much smaller thing than an error banner over a fight in progress.
func load_refresh(floor: int) -> void:
	if _oracle_base_url.is_empty():
		return
	if _refresh_http == null:
		# Built on first need rather than in `_ready`, unlike `_http`: a refresh
		# only ever happens against a live oracle, so every offline run — the
		# whole headless suite included — would otherwise carry a network node it
		# never reaches. Same reasoning this class states for not being an
		# autoload.
		_refresh_http = HTTPRequest.new()
		_refresh_http.name = "RefreshRequest"
		add_child(_refresh_http)
		_refresh_http.request_completed.connect(_on_refresh_completed)
	elif _pending_refresh_floor >= 0:
		_refresh_http.cancel_request()
	_pending_refresh_floor = floor
	_refresh_http.timeout = request_timeout_s
	var error := _refresh_http.request(
		floor_url(_oracle_base_url, _world_id, floor), OracleHttp.build_headers(_oracle_token)
	)
	if error != OK:
		_pending_refresh_floor = -1
		push_warning("floors: could not refresh floor %d (%d)" % [floor, error])


func _on_refresh_completed(
	result: int, code: int, _headers: PackedStringArray, body: PackedByteArray
) -> void:
	var floor := _pending_refresh_floor
	_pending_refresh_floor = -1
	if result != HTTPRequest.RESULT_SUCCESS or code != OracleHttp.HTTP_OK:
		push_warning("floors: refresh of floor %d did not land (%d/%d)" % [floor, result, code])
		return
	var parsed: Variant = JSON.parse_string(body.get_string_from_utf8())
	if not parsed is Dictionary:
		push_warning("floors: refresh of floor %d is not a floor document" % floor)
		return
	# Validated on the same contract the full load is, for the same reason: a
	# document the two sides disagree about must not reach the arena.
	var errors := ContractLoader.validate("floor", parsed)
	if not errors.is_empty():
		push_warning("floors: refresh of floor %d violates the contract: %s" % [floor, errors[0]])
		return
	refresh_loaded.emit(parsed as Dictionary)


## `POST /worlds/{world}/floors/{floor}/entered` — the floor the player just
## arrived on, so the oracle generates the next one while it is being played.
## Best effort by design: a floor already on screen must not be taken down by a
## pre-generation request that did not land.
func notify_entered(floor: int) -> void:
	if _oracle_base_url.is_empty():
		return
	var entered := HTTPRequest.new()
	entered.name = "EnteredRequest"
	entered.timeout = request_timeout_s
	add_child(entered)
	entered.request_completed.connect(
		func(_result: int, code: int, _headers: PackedStringArray, _body: PackedByteArray) -> void:
			if code != HTTPClient.RESPONSE_ACCEPTED:
				push_warning("floors: oracle did not accept entered(%d): %d" % [floor, code])
			entered.queue_free()
	)
	var url := "%s/entered" % floor_url(_oracle_base_url, _world_id, floor)
	if entered.request(url, OracleHttp.build_headers(_oracle_token), HTTPClient.METHOD_POST) != OK:
		push_warning("floors: could not send entered(%d)" % floor)
		entered.queue_free()


## Pure, so the oracle path's request shape is assertable without binding a
## socket — the same split `GameBootstrap._parse_endpoint` already uses.
static func floor_url(base_url: String, world: String, floor: int) -> String:
	return "%s/worlds/%s/floors/%d" % [base_url.rstrip("/"), world, floor]


func _load_local(floor: int) -> void:
	if floor < 0:
		_fail("offline floor %d is outside the sandbox range" % floor)
		return
	if floor > LOCAL_GENERATED_FLOOR_MAX:
		_fail(OFFLINE_PAST_CAP_FORMAT % [floor, LOCAL_GENERATED_FLOOR_MAX])
		return
	var path := LOCAL_FLOOR_PATH % floor
	if not FileAccess.file_exists(path):
		var seed := (
			_local_seed if _local_seed != 0 else LocalFloorGenerator.seed_for_world(_world_id)
		)
		var generated := LocalFloorGenerator.build(_world_id, floor, seed, _spawn_attributes)
		_accept(_remembered(generated), "generated offline floor %d" % floor)
		return
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		_fail("cannot read %s" % path)
		return
	_accept(_remembered(JSON.parse_string(file.get_as_text())), path)


## Stamp the local record's rotation on bundled and generated floors alike.
## Only a lost persona carries the record's rumors. Anything that is not a
## document passes through for `_accept` to refuse.
func _remembered(parsed: Variant) -> Variant:
	if not parsed is Dictionary:
		return parsed
	return RecordRumors.overlay(parsed, local_record)


func _on_request_completed(
	result: int, code: int, _headers: PackedStringArray, body: PackedByteArray
) -> void:
	_in_flight = false
	var floor := _pending_floor
	if result == HTTPRequest.RESULT_TIMEOUT:
		_retry_or_fail(
			floor,
			(
				"the server did not answer for floor %d within %d seconds"
				% [floor, int(request_timeout_s)]
			),
			true
		)
		return
	if result != HTTPRequest.RESULT_SUCCESS:
		_retry_or_fail(floor, "the server is unreachable for floor %d (%d)" % [floor, result], true)
		return
	if code != OracleHttp.HTTP_OK:
		_retry_or_fail(
			floor, "the server answered %d for floor %d" % [code, floor], code >= 500 or code == 0
		)
		return
	_pending_floor = -1
	_load_attempt = 0
	_accept(JSON.parse_string(body.get_string_from_utf8()), "floor %d" % floor)


func _retry_or_fail(floor: int, reason: String, retryable: bool) -> void:
	if floor < 0 or floor != _pending_floor:
		return
	if retryable and _load_attempt < ORACLE_LOAD_RETRY_COUNT:
		_retry_floor = floor
		_retry_remaining_s = ORACLE_LOAD_RETRY_DELAY_S
		push_warning(
			(
				"floors: %s; retrying in %.0fs (%d/%d)"
				% [reason, ORACLE_LOAD_RETRY_DELAY_S, _load_attempt, ORACLE_LOAD_RETRY_COUNT]
			)
		)
		return
	_pending_floor = -1
	_retry_floor = -1
	_retry_remaining_s = 0.0
	_fail(reason)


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
