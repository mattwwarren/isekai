extends GdUnitTestSuite

## A stepped wanderer is somebody the player can talk to (RFC 0019 B2, acceptance
## 2). It stands on a floor whose document does not name it, so the seams that
## matter are the nearest conversation target (it resolves by the body's own
## persona id, whatever floor the document named) and the request the authority
## sends: the oracle reads the persona out of the document of the `floor` it is
## sent, so the payload names the wanderer's home floor (R3).

const WANDERER := "persona:w:0"
const WANDERER_BODY := "npc:persona:w:0"
const HOME := 2
const STEPPED_TO := 1

var _arena: Arena
var _player: PlayerActor
var _wanderer: NPCSquare
## A host that accepts a connection and never answers.
var _stalled: StalledServer = null


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.turn_controller.enabled = false
	_player = TestSupport.add_player_to_arena(self, _arena, "player:talker")
	for floor in [0, 1, HOME]:
		_arena.build_floor(_doc(floor))
		assert_bool(FloorFixtures.cleanse(_arena)).is_true()
	# Step the wanderer onto floor 1 by hand (the private table is the roster's
	# own state), then build that floor: the walk to it is a separate suite's.
	_arena.build_floor(_doc(STEPPED_TO))
	var held: Dictionary = _arena.wanderer_roster._wanderers[WANDERER]
	held["floor"] = STEPPED_TO
	held["arrival"] = WandererRoster.STAIRS_ARRIVAL
	_arena.wanderer_roster.spawn_present()
	_wanderer = _arena.actor_for_id(WANDERER_BODY) as NPCSquare
	if _wanderer != null:
		_player.global_position = _wanderer.global_position


func after_test() -> void:
	if _stalled != null:
		_stalled.close()
	_stalled = null
	EventSink.clear()
	await get_tree().process_frame
	TestSupport.assert_input_flag_clear(self)


func test_a_stepped_wanderer_is_the_nearest_conversation_target_with_its_own_persona_id() -> void:
	assert_object(_wanderer).is_not_null()
	assert_int(_arena.floor_index).is_equal(STEPPED_TO)

	var target := _player.nearest_conversation_target()

	assert_object(target).is_same(_wanderer)
	assert_str(target.persona_id).is_equal(WANDERER)


func test_open_conversation_succeeds_on_a_stepped_wanderer() -> void:
	assert_bool(_player.open_conversation()).is_true()
	assert_bool(_player.screens.is_conversation_screen_open()).is_true()


func test_request_payload_carries_the_persona_id_and_its_home_floor_not_the_current_floor() -> void:
	var payload := _arena.conversation_flow.request_payload(_player, _wanderer, "Well met.")

	assert_str(String(payload["persona_id"])).is_equal(WANDERER)
	assert_int(int(payload["floor"])).is_equal(HOME)
	assert_int(_arena.floor_index).is_not_equal(HOME)
	assert_str(String(payload["actor"])).is_equal(_player.actor_id)
	assert_str(String(payload["message"])).is_equal("Well met.")


func test_a_non_wanderer_payload_floor_is_unchanged() -> void:
	var fixed: NPCSquare = auto_free(
		TestSupport.add_npc_to_arena(
			_arena,
			"npc:persona:0:0",
			Vector2(40.0, 0.0),
			TestSupport.make_persona("persona:0:0", "Oreni")
		)
	)

	var payload := _arena.conversation_flow.request_payload(_player, fixed, "Hello.")

	assert_int(int(payload["floor"])).is_equal(_arena.floor_index)
	assert_str(String(payload["persona_id"])).is_equal("persona:0:0")


func test_begin_conversation_on_a_stepped_wanderer_reaches_the_transport() -> void:
	_stalled = StalledServer.new()
	var port := _stalled.listen()
	assert_int(port).is_greater(0)
	_arena.conversation_client.configure("http://127.0.0.1:%d" % port, "world-1", "")

	var begun := _arena.conversation_flow.begin_conversation(_player, _wanderer, "Well met.")

	assert_bool(begun).is_true()
	for _i in 100:
		_stalled.drain()
		if _stalled.connection_count() > 0:
			break
		await get_tree().create_timer(0.05).timeout
	assert_int(_stalled.connection_count()).is_equal(1)
	_arena.conversation_client.cancel_all()


func _doc(floor: int) -> Dictionary:
	var wanderers := [FloorFixtures.wanderer_persona(WANDERER)] if floor == HOME else []
	return FloorFixtures.make_wanderer_floor_doc(floor, wanderers)
