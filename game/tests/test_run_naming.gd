extends GdUnitTestSuite

# RFC 0010 B1: the game names the run on its hello, closes it with one `run_ended`
# frame, and reads the floor's rotation and name. Every test drives the stub link
# (`TestSupport.StubPeer`), so none touches a model or a socket.

const _SEED := 4242
const _KILLER_ID := "enemy:closer"
const _KILLING_BLOW := 1.0e6
## Real fixtures, never a document written out of this suite's own head.
const _FLOOR_NO_ROTATION := "%s/fixtures/floor/valid/01_basic.json"
const _FLOOR_ROTATION_ONE := "%s/fixtures/floor/valid/07_rotation_one_persona_ids.json"

var _arena: Arena
var _peer: TestSupport.StubPeer
## Every payload `EventSink` accepted as a run end, as the game reported it (before
## the link stamps its epoch): what the log line is asserted against.
var _ended: Array = []


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_ended = []
	EventSink.run_ended_submitted.connect(_record_ended)
	_install_peer()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)


func after_test() -> void:
	EventSink.run_ended_submitted.disconnect(_record_ended)
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.reset_oracle_link()
	TestSupport.assert_input_flag_clear(self)


# --- the run id on hello -----------------------------------------------------


func test_start_run_names_the_run_on_a_hello_carrying_the_link_epoch_and_seed() -> void:
	TestSupport.connect_oracle_link()
	_arena.run_state.start_run(_SEED)
	OracleLink.poll(TestSupport.LINK_TICK)

	var expected := "%s:%d" % [OracleLink.buffer().epoch(), _SEED]
	var hello := _last_hello()
	assert_str(String(hello["payload"]["run"])).is_equal(expected)
	assert_str(_arena.run_state.run_id).is_equal(expected)
	assert_array(ContractLoader.validate("link_message", hello)).is_empty()


func test_naming_a_run_after_the_link_greeted_sends_one_more_hello() -> void:
	TestSupport.connect_oracle_link()
	assert_array(TestSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_HELLO)).has_size(1)
	assert_bool((_last_hello()["payload"] as Dictionary).has("run")).is_false()

	_arena.run_state.start_run(_SEED)
	OracleLink.poll(TestSupport.LINK_TICK)
	assert_array(TestSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_HELLO)).has_size(2)
	assert_str(String(_last_hello()["payload"]["run"])).is_equal(_arena.run_state.run_id)

	assert_str(OracleLink.name_run(_SEED)).is_equal(_arena.run_state.run_id)
	OracleLink.poll(TestSupport.LINK_TICK)
	assert_array(TestSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_HELLO)).has_size(2)


func test_two_launches_and_two_seeds_never_share_a_run_id() -> void:
	TestSupport.connect_oracle_link()
	_arena.run_state.start_run(_SEED)
	var first_launch: String = _arena.run_state.run_id
	_arena.run_state.start_run(_SEED + 1)
	assert_str(_arena.run_state.run_id).is_not_equal(first_launch)

	TestSupport.reset_oracle_link()
	_install_peer()
	TestSupport.connect_oracle_link()
	_arena.run_state.start_run(_SEED)

	assert_str(_arena.run_state.run_id).is_not_empty()
	assert_str(_arena.run_state.run_id).is_not_equal(first_launch)


func test_a_reconnect_hello_carries_the_same_run_id() -> void:
	TestSupport.connect_oracle_link()
	_arena.run_state.start_run(_SEED)
	OracleLink.poll(TestSupport.LINK_TICK)
	var run_id: String = _arena.run_state.run_id

	_reconnect()

	assert_str(String(_last_hello()["payload"]["run"])).is_equal(run_id)


func test_offline_start_run_names_nothing_and_opens_no_peer() -> void:
	OracleLink.configure("", TestSupport.ORACLE_WORLD, "")
	_arena.run_state.start_run(_SEED)
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_str(_arena.run_state.run_id).is_empty()
	assert_str(_peer.url).is_empty()
	assert_array(TestSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_HELLO)).is_empty()


# --- the run_ended frame -----------------------------------------------------


func test_a_death_run_sends_one_run_ended_frame_and_logs_it() -> void:
	var run_id := _start_linked_run()
	var bodies: Array[PlayerActor] = [_body("player:a"), _body("player:b")]
	_arena.run_state.on_floor_built(3)
	for body: PlayerActor in bodies:
		body.hp_max = 1.0
		body.take_damage(_KILLING_BLOW, _KILLER_ID)

	await TestSupport.finish_death(self, _arena)
	OracleLink.poll(TestSupport.LINK_TICK)

	var frames := TestSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_RUN_ENDED)
	assert_array(frames).has_size(1)
	var frame: Dictionary = frames[0]
	var payload: Dictionary = frame["payload"]
	assert_str(String(payload["reason"])).is_equal("death")
	assert_int(int(payload["deepest_floor"])).is_equal(_arena.run_state.deepest_floor)
	assert_array(payload["actors"]).is_equal(["player:a", "player:b"])
	assert_str(String(payload["run"])).is_equal(_arena.run_state.run_id)
	assert_str(String(payload["epoch"])).is_equal(OracleLink.buffer().epoch())
	assert_array(ContractLoader.validate("link_message", frame)).is_empty()
	assert_array(_ended).has_size(1)
	assert_str(EventSink.run_ended_log_line(_ended[0])).is_equal(
		(
			"link_run_ended: run=%s reason=death deepest_floor=%d actors=%s"
			% [run_id, 3, ",".join(["player:a", "player:b"])]
		)
	)


func test_a_returned_run_ends_as_returned() -> void:
	_start_linked_run()

	_arena.game_over.end_game(_body("player:back"), GameOverFlow.GAME_OVER_RETURNED)
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_str(_only_run_ended()["reason"]).is_equal("returned")


## One body stands in the hub, the last body falls: not every body died, so `death`
## (the only reason that turns the wheel) would be the wrong word.
func test_a_mixed_party_ends_as_returned() -> void:
	_start_linked_run()
	var back := _body("player:back")
	var fallen := _body("player:fallen")
	_arena.run_state.bottom_answers[back.actor_id] = {"state": RunBottom.RETURNED, "floor": 10}
	fallen.hp_max = 1.0
	fallen.take_damage(_KILLING_BLOW, _KILLER_ID)
	await TestSupport.finish_death(self, _arena)
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_str(_only_run_ended()["reason"]).is_equal("returned")


func test_the_run_ends_once_however_often_the_game_is_ended() -> void:
	_start_linked_run()
	var player := _body("player:a")

	_arena.game_over.end_game(player)
	_arena.game_over.end_game(player)
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(TestSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_RUN_ENDED)).has_size(1)
	assert_array(_ended).has_size(1)


func test_a_body_that_is_not_the_authority_never_sends_a_run_end() -> void:
	_start_linked_run()
	var player := _body("player:a")
	_arena.set_multiplayer_authority(multiplayer.get_unique_id() + 1)

	_arena.game_over.end_game(player)
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(TestSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_RUN_ENDED)).is_empty()
	assert_bool(_arena.run_state.is_active()).is_true()


func test_an_offline_run_end_reports_nothing() -> void:
	OracleLink.configure("", TestSupport.ORACLE_WORLD, "")
	_arena.run_state.start_run(_SEED)
	var player := _body("player:a")

	_arena.game_over.end_game(player)

	assert_bool(_arena.run_state.is_active()).is_false()
	assert_array(_ended).is_empty()


func test_an_unacked_run_end_is_resent_identically_after_a_reconnect() -> void:
	_start_linked_run()
	_arena.game_over.end_game(_body("player:a"))
	OracleLink.poll(TestSupport.LINK_TICK)
	var first: Dictionary = _only_run_ended_frame()

	_reconnect()

	var replayed := TestSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_RUN_ENDED)
	assert_array(replayed).has_size(1)
	assert_dict(replayed[0]).is_equal(first)
	var types: Array = _peer.sent.map(func(frame: Dictionary) -> String: return frame["type"])
	(
		assert_bool(
			(
				types.find(ContractLinkChecks.TYPE_HELLO)
				< types.find(ContractLinkChecks.TYPE_RUN_ENDED)
			)
		)
		. is_true()
	)


func test_deepest_floor_is_the_high_water_mark_and_resets_per_run() -> void:
	_start_linked_run()
	_arena.run_state.on_floor_built(3)
	_arena.run_state.on_floor_built(1)
	assert_int(_arena.run_state.deepest_floor).is_equal(3)
	assert_int(_arena.run_state.current_floor).is_equal(1)

	_arena.game_over.end_game(_body("player:a"))
	OracleLink.poll(TestSupport.LINK_TICK)
	assert_int(int(_only_run_ended()["deepest_floor"])).is_equal(3)

	_arena.run_state.start_run(_SEED)
	assert_int(_arena.run_state.deepest_floor).is_equal(0)


# --- the floor's rotation and name --------------------------------------------


func test_floor_state_reads_the_rotation_and_name_off_the_live_document() -> void:
	_arena.floor_state.floor_doc = {"rotation": 2, "name": "The Salt Stair"}
	assert_int(_arena.floor_state.rotation()).is_equal(2)
	assert_str(_arena.floor_state.floor_name()).is_equal("The Salt Stair")

	_arena.floor_state.floor_doc = {}
	assert_int(_arena.floor_state.rotation()).is_equal(0)
	assert_str(_arena.floor_state.floor_name()).is_empty()


func test_floor_state_reads_the_shipped_floor_fixtures() -> void:
	var contract := ContractLoader.contract_dir()
	_arena.floor_state.floor_doc = TestSupport.make_floor_doc(_FLOOR_NO_ROTATION % contract)
	assert_int(_arena.floor_state.rotation()).is_equal(0)
	assert_str(_arena.floor_state.floor_name()).is_empty()

	_arena.floor_state.floor_doc = TestSupport.make_floor_doc(_FLOOR_ROTATION_ONE % contract)
	assert_int(_arena.floor_state.rotation()).is_equal(1)
	assert_str(_arena.floor_state.floor_name()).is_equal("The Floor of Lamps")


# --- the loader and the log lines ---------------------------------------------


func test_the_loader_validates_a_run_ended_payload_by_its_bare_type() -> void:
	var good := {
		"run": "e1:42", "reason": "death", "deepest_floor": 3, "actors": ["p1"], "epoch": "e1"
	}
	assert_array(ContractLoader.validate(ContractLinkChecks.TYPE_RUN_ENDED, good)).is_empty()

	var no_epoch := good.duplicate()
	no_epoch.erase("epoch")
	var bad_payloads := [
		good.merged({"reason": "abandoned"}, true),
		no_epoch,
		good.merged({"actors": []}, true),
		good.merged({"actors": ["a", "b", "c", "d", "e", "f", "g", "h", "i"]}, true),
		good.merged({"run": ""}, true),
	]
	for bad: Dictionary in bad_payloads:
		assert_array(ContractLoader.validate(ContractLinkChecks.TYPE_RUN_ENDED, bad)).is_not_empty()


func test_a_hello_with_a_run_validates_and_an_empty_run_does_not() -> void:
	var frame := {
		"type": ContractLinkChecks.TYPE_HELLO, "seq": 1, "payload": _hello_with_run("e1:42")
	}
	assert_array(ContractLoader.validate("link_message", frame)).is_empty()
	frame["payload"] = _hello_with_run("")
	assert_array(ContractLoader.validate("link_message", frame)).is_not_empty()


func test_the_log_lines_have_the_pinned_formats() -> void:
	assert_str(OracleLink.hello_log_line(_hello_with_run("e1:42", ["a", "b"]))).is_equal(
		"link_hello: run=e1:42 actors=2"
	)
	assert_str(OracleLink.hello_log_line({"world": "w", "last_ack": 0})).is_equal(
		"link_hello: run=none actors=0"
	)
	var ended := {"run": "e1:42", "reason": "death", "deepest_floor": 3, "actors": ["p1", "p2"]}
	assert_str(EventSink.run_ended_log_line(ended)).is_equal(
		"link_run_ended: run=e1:42 reason=death deepest_floor=3 actors=p1,p2"
	)


# --- helpers ------------------------------------------------------------------


func _record_ended(payload: Dictionary) -> void:
	_ended.append(payload)


func _install_peer() -> void:
	_peer = TestSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer


## The link up and greeted, then the run started on it. Returns the run id as the
## hello carried it, so a test reads the id off the wire rather than off the game.
func _start_linked_run() -> String:
	TestSupport.connect_oracle_link()
	_arena.run_state.start_run(_SEED)
	OracleLink.poll(TestSupport.LINK_TICK)
	return String(_last_hello()["payload"]["run"])


func _body(actor_id: String) -> PlayerActor:
	return TestSupport.add_player_to_arena(self, _arena, actor_id)


func _last_hello() -> Dictionary:
	return TestSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_HELLO)[-1]


func _only_run_ended_frame() -> Dictionary:
	var frames := TestSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_RUN_ENDED)
	assert_array(frames).has_size(1)
	return frames[0]


func _only_run_ended() -> Dictionary:
	return _only_run_ended_frame()["payload"]


## A hello payload naming a run, with `actors` only when given: the narrower frame.
func _hello_with_run(run_id: String, actors: Array = []) -> Dictionary:
	var hello := {"world": TestSupport.ORACLE_WORLD, "last_ack": 0, "run": run_id}
	if not actors.is_empty():
		hello["actors"] = actors
	return hello


## Drop the socket and let the link redial a fresh stub peer, as a real reconnect.
func _reconnect() -> void:
	_peer.drop()
	OracleLink.poll(TestSupport.LINK_TICK)
	_install_peer()
	OracleLink.poll(OracleLink.BACKOFF_START_S)
	OracleLink.poll(TestSupport.LINK_TICK)
