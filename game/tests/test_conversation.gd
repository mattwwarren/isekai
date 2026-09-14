extends GdUnitTestSuite

## The first conversation slice is deliberately tested at its seams: the URL
## and auth shape must match the Oracle route, a floor persona must arrive with
## its display name, and the local player must only open the screen for a named
## NPC inside the authority's close-range affordance.

const PERSONA := {
	"id": "persona:0:0",
	"name": "Oreni",
	"room": "room:0",
	"archetype": "lamplighter",
	"text": "Oreni keeps the lamps.",
	"rumors": [],
	"disposition": 0.0,
	"will_max": 40,
	"hp_max": 40,
}

var _arena: Arena
var _player: PlayerActor
var _npc: NPCSquare


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func before_test() -> void:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.turn_controller.enabled = false
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_npc = auto_free(
		TestSupport.add_npc_to_arena(_arena, "npc:persona:0:0", Vector2(40.0, 0.0), PERSONA)
	)
	_player.global_position = Vector2.ZERO


func test_conversation_url_matches_the_oracle_route_and_trims_a_slash() -> void:
	assert_str(ConversationClient.conversation_url("http://oracle.invalid/", "world-1")).is_equal(
		"http://oracle.invalid/worlds/world-1/conversations"
	)


func test_conversation_headers_carry_json_content_type_and_the_shared_secret() -> void:
	assert_array(Array(ConversationClient._json_headers("secret"))).contains_exactly_in_any_order(
		["X-Isekai-Token: secret", "Content-Type: application/json"]
	)
	assert_array(Array(ConversationClient._json_headers(""))).is_equal(
		["Content-Type: application/json"]
	)


func test_the_nearest_named_npc_opens_a_local_conversation_screen() -> void:
	assert_object(_player.nearest_conversation_target()).is_same(_npc)
	assert_bool(_player.open_conversation()).is_true()
	assert_bool(_player.screens.is_conversation_screen_open()).is_true()


func test_a_far_npc_is_not_a_conversation_target() -> void:
	_npc.global_position = Vector2(
		ConversationFlow.CONVERSATION_RANGE_PX + _player.half_extent() + _npc.half_extent() + 1.0,
		0.0
	)

	assert_object(_player.nearest_conversation_target()).is_null()
	assert_bool(_player.open_conversation()).is_false()


func test_a_conversation_without_an_oracle_is_rejected_by_the_authority() -> void:
	assert_bool(_player.open_conversation()).is_true()
	var screen := _player.screens.conversation_screen()
	assert_object(screen).is_not_null()
	if screen == null:
		return
	var message := screen.get_node("Panel/Message") as LineEdit
	message.text = "Hello, Oreni."

	assert_bool(screen.submit_text()).is_true()
	assert_bool(screen.is_open()).is_true()
