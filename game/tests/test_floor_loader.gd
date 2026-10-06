extends GdUnitTestSuite

# Two paths into one signal: the oracle over HTTP, and `res://floors/local` when
# no oracle is configured. The local path is asserted end to end — it is the
# offline sandbox, so it has to actually be playable, and it ends at floor ten
# (`LOCAL_GENERATED_FLOOR_MAX`): the full descent is the oracle's. The oracle path is
# asserted at request shape only: standing a FastAPI+Postgres oracle up inside a
# gdUnit4 run is a cross-language harness this ticket does not buy, and the two
# request-shape helpers are pure exactly so that gap stays a harness gap rather
# than an untested-code gap.

# A local port nothing listens on, so the request is genuinely issued and
# genuinely in flight without reaching anything. What is under test is the
# in-flight guard, not an answer, so a refused address is the whole point.
const UNREACHABLE_ORACLE := "http://127.0.0.1:1"

var _loader: FloorLoader
var _loaded: Array = []
var _failed: Array = []
# A host that accepts a connection and never answers (#498). Private to this
# suite: the only test that needs one is the stalled-oracle case.
var _stall_server: TCPServer = null
var _stall_peers: Array[StreamPeerTCP] = []


func after_test() -> void:
	for peer in _stall_peers:
		peer.disconnect_from_host()
	_stall_peers.clear()
	if _stall_server != null:
		_stall_server.stop()
	_stall_server = null
	TestSupport.assert_input_flag_clear(self)


## Listens on a port the OS chose and returns it. Nothing ever answers.
func _listen_stalled() -> int:
	_stall_server = TCPServer.new()
	assert_int(_stall_server.listen(0, "127.0.0.1")).is_equal(OK)
	return _stall_server.get_local_port()


## Takes every connection waiting in the backlog and holds it open and unanswered.
## Without `take_connection()` the server never counts a connection at all.
func _drain_stalled() -> void:
	while _stall_server.is_connection_available():
		_stall_peers.append(_stall_server.take_connection())


func before_test() -> void:
	_loaded = []
	_failed = []
	_loader = auto_free(FloorLoader.new())
	add_child(_loader)
	_loader.floor_loaded.connect(func(doc: Dictionary) -> void: _loaded.append(doc))
	_loader.floor_load_failed.connect(func(reason: String) -> void: _failed.append(reason))
	_loader.configure("", GameBootstrap.DEFAULT_WORLD_ID, "")


func test_local_mode_loads_a_bundled_floor_document() -> void:
	_loader.load_floor(0)
	assert_array(_failed).is_empty()
	assert_int(_loaded.size()).is_equal(1)
	var doc: Dictionary = _loaded[0]
	assert_int(int(doc["floor"])).is_equal(0)
	assert_array(doc["rooms"]).is_not_empty()


func test_every_bundled_local_floor_is_numbered_for_its_own_slot() -> void:
	for index in FloorLoader.LOCAL_FLOOR_COUNT:
		_loader.load_floor(index)
	assert_array(_failed).is_empty()
	assert_int(_loaded.size()).is_equal(FloorLoader.LOCAL_FLOOR_COUNT)
	for index in FloorLoader.LOCAL_FLOOR_COUNT:
		var doc: Dictionary = _loaded[index]
		(
			assert_int(int(doc["floor"]))
			. override_failure_message("local floor %d reports a different depth" % index)
			. is_equal(index)
		)


## Descending past the offline cap (floor ten, the first boss floor) is a dead
## end, not a crash: the arena puts the reason on screen and keeps the floor it
## already has. The reason names the floor and says the full descent is online.
func test_a_missing_local_floor_fails_visibly_rather_than_crashing() -> void:
	var out_of_range_floor := FloorLoader.LOCAL_GENERATED_FLOOR_MAX + 1
	assert_int(out_of_range_floor).is_equal(LocalFloorGenerator.BOSS_FLOOR_INTERVAL + 1)
	_loader.load_floor(out_of_range_floor)
	assert_array(_loaded).is_empty()
	assert_int(_failed.size()).is_equal(1)
	assert_str(_failed[0]).is_equal(
		(
			FloorLoader.OFFLINE_PAST_CAP_FORMAT
			% [out_of_range_floor, FloorLoader.LOCAL_GENERATED_FLOOR_MAX]
		)
	)
	assert_str(_failed[0]).contains("floor 11")


## The cap is floor ten itself: the false bottom loads offline, the next floor
## does not.
func test_offline_floor_ten_loads() -> void:
	_loader.load_floor(LocalFloorGenerator.BOSS_FLOOR_INTERVAL)
	assert_array(_failed).is_empty()
	assert_int(_loaded.size()).is_equal(1)
	assert_int(int((_loaded[0] as Dictionary)["floor"])).is_equal(10)


func test_offline_floors_past_ten_are_each_refused() -> void:
	for floor: int in [11, 12, 9999]:
		_loaded = []
		_failed = []
		_loader.load_floor(floor)
		assert_array(_loaded).override_failure_message("floor %d loaded" % floor).is_empty()
		assert_int(_failed.size()).override_failure_message("floor %d" % floor).is_equal(1)
		if _failed.size() == 1:
			assert_str(_failed[0]).contains("floor %d" % floor)


## Online, the cap does not apply: the floor is asked of the oracle, and nothing
## fails synchronously. The unreachable address fails later, asynchronously.
func test_online_floors_past_ten_are_requested_of_the_oracle() -> void:
	_loader.configure(UNREACHABLE_ORACLE, GameBootstrap.DEFAULT_WORLD_ID, "")
	for floor: int in [11, 9999]:
		_loader.load_floor(floor)
		assert_int(_loader._pending_floor).is_equal(floor)
		assert_array(_failed).override_failure_message("floor %d" % floor).is_empty()
	assert_array(_loaded).is_empty()


func test_is_offline_follows_the_configured_oracle() -> void:
	assert_bool(_loader.is_offline()).is_true()
	_loader.configure(UNREACHABLE_ORACLE, GameBootstrap.DEFAULT_WORLD_ID, "")
	assert_bool(_loader.is_offline()).is_false()
	_loader.configure("", GameBootstrap.DEFAULT_WORLD_ID, "")
	assert_bool(_loader.is_offline()).is_true()


func test_a_failed_load_shows_an_error_label_on_the_arena() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	# Floor eleven: the first floor past the offline cap.
	var out_of_range_floor := FloorLoader.LOCAL_GENERATED_FLOOR_MAX + 1
	arena.floor_loader.load_floor(out_of_range_floor)
	assert_str(arena.last_floor_error()).is_not_empty()
	var label: Label = arena.get_node_or_null("FloorError")
	assert_bool(label != null).override_failure_message("no error label on the arena").is_true()
	if label != null:
		assert_bool(label.visible).is_true()
		assert_str(label.text).is_not_empty()


## Two descents inside one frame, so no polling has run and the first request is
## certainly still in flight when the second arrives. Reusing a busy
## `HTTPRequest` returns `ERR_BUSY`, which the loader used to put on screen as a
## floor it could not reach — a transport failure reported for a transport that
## was never asked.
func test_a_second_load_while_one_is_in_flight_does_not_report_a_failure() -> void:
	_loader.configure(UNREACHABLE_ORACLE, GameBootstrap.DEFAULT_WORLD_ID, "")
	_loader.load_floor(0)
	_loader.load_floor(1)
	(
		assert_array(_failed)
		. override_failure_message("a second in-flight load reported the oracle unreachable")
		. is_empty()
	)
	assert_array(_loaded).is_empty()


## An `HTTPRequest` with no timeout waits forever on a host that accepts and
## never answers, so the arena would sit on "loading" with no way out (D-AUTH).
func test_a_floor_request_carries_a_timeout() -> void:
	_loader.configure(UNREACHABLE_ORACLE, GameBootstrap.DEFAULT_WORLD_ID, "")
	_loader.load_floor(0)

	var request := _loader.get_node("HTTPRequest") as HTTPRequest
	assert_float(request.timeout).is_equal(FloorLoader.ORACLE_LOAD_TIMEOUT_S)
	assert_float(request.timeout).is_greater(0.0)


func test_the_refresh_and_entered_requests_carry_a_timeout() -> void:
	_loader.configure(UNREACHABLE_ORACLE, GameBootstrap.DEFAULT_WORLD_ID, "")
	_loader.load_refresh(0)
	_loader.notify_entered(0)

	var refresh := _loader.get_node("RefreshRequest") as HTTPRequest
	var entered := _loader.get_node("EnteredRequest") as HTTPRequest
	assert_float(refresh.timeout).is_greater(0.0)
	assert_float(entered.timeout).is_greater(0.0)


## The stated maximum wait: every attempt times out, the loader retries to the
## cap, then fails on screen. The timeout is shortened through the public seam;
## the retry gap is collapsed by feeding `_process` its own delay.
func test_a_stalled_oracle_is_retried_five_times_then_fails_visibly() -> void:
	var port := _listen_stalled()
	_loader.configure("http://127.0.0.1:%d" % port, GameBootstrap.DEFAULT_WORLD_ID, "")
	_loader.request_timeout_s = 0.2

	_loader.load_floor(0)
	for _i in 100:
		_drain_stalled()
		_loader._process(FloorLoader.ORACLE_LOAD_RETRY_DELAY_S)
		await get_tree().create_timer(0.05).timeout
		if not _failed.is_empty():
			break
	_drain_stalled()

	assert_int(_stall_peers.size()).is_equal(FloorLoader.ORACLE_LOAD_RETRY_COUNT)
	assert_array(_loaded).is_empty()
	assert_int(_failed.size()).is_equal(1)
	assert_str(_failed[0]).contains("did not answer")
	assert_str(_failed[0]).contains("floor 0")


## Matches `oracle/isekai_oracle/api/floors.py`'s own router prefix and route.
func test_floor_url_matches_the_oracle_route() -> void:
	assert_str(FloorLoader.floor_url("http://x", "world-1", 3)).is_equal(
		"http://x/worlds/world-1/floors/3"
	)


func test_floor_url_does_not_double_a_trailing_slash() -> void:
	assert_str(FloorLoader.floor_url("http://x/", "world-1", 3)).is_equal(
		"http://x/worlds/world-1/floors/3"
	)


## An empty token is the oracle's own "the check is disabled" value, so it has
## to send no header at all rather than an empty one. `build_headers` itself
## lives on `OracleHttp`, shared by every oracle client.
func test_build_headers_is_empty_without_a_token() -> void:
	assert_array(OracleHttp.build_headers("")).is_empty()


func test_build_headers_carries_the_isekai_token() -> void:
	assert_array(Array(OracleHttp.build_headers("secret"))).is_equal(["X-Isekai-Token: secret"])
