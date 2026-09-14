extends GdUnitTestSuite

# Two paths into one signal: the oracle over HTTP, and `res://floors/local` when
# no oracle is configured. The local path is asserted end to end — it is the
# offline sandbox, so it has to actually be playable. The oracle path is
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


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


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


## Descending past the bundled sandbox is a dead end, not a crash: the arena
## puts the reason on screen and keeps the floor it already has.
func test_a_missing_local_floor_fails_visibly_rather_than_crashing() -> void:
	var out_of_range_floor := FloorLoader.LOCAL_GENERATED_FLOOR_MAX + 1
	_loader.load_floor(out_of_range_floor)
	assert_array(_loaded).is_empty()
	assert_int(_failed.size()).is_equal(1)
	assert_str(_failed[0]).is_not_empty()


func test_a_failed_load_shows_an_error_label_on_the_arena() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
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
## to send no header at all rather than an empty one. `build_headers` itself now
## lives on `OracleHttp`, shared with `DecayClient` -- see its own suite's
## `test_the_decay_urls_escape_the_actor_id` for the same two assertions there.
func test_build_headers_is_empty_without_a_token() -> void:
	assert_array(OracleHttp.build_headers("")).is_empty()


func test_build_headers_carries_the_isekai_token() -> void:
	assert_array(Array(OracleHttp.build_headers("secret"))).is_equal(["X-Isekai-Token: secret"])
