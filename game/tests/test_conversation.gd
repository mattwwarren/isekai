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
# A host that accepts a connection and never answers (#510).
var _stalled: StalledServer = null
# The stale-completion case's state is suite members, not locals: a lambda would
# capture a local by value and never see the handler's writes.
var _completions: Array[Dictionary] = []
var _stale_request: HTTPRequest = null
var _replayed := false


func after_test() -> void:
	if _stalled != null:
		_stalled.close()
	_stalled = null
	TestSupport.assert_input_flag_clear(self)


func before_test() -> void:
	_completions = []
	_stale_request = null
	_replayed = false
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


## The request is bounded before it is sent: an unbounded `HTTPRequest` is the
## hole #510 closes. Read synchronously, before the request can complete.
func test_a_conversation_request_carries_the_bounded_timeout() -> void:
	var client := auto_free(ConversationClient.new()) as ConversationClient
	add_child(client)
	client.configure("http://127.0.0.1:1", "world-1", "")

	assert_bool(client.request("conversation:t", {"message": "hi"})).is_true()

	var http := client.get_node("ConversationRequest") as HTTPRequest
	assert_object(http).is_not_null()
	assert_float(http.timeout).is_greater(0.0)
	assert_float(http.timeout).is_equal(ConversationClient.ORACLE_CONVERSATION_TIMEOUT_S)
	assert_float(client.request_timeout_s).is_equal(
		ConversationClient.ORACLE_CONVERSATION_TIMEOUT_S
	)


## A host that accepts and never answers ends in one completion carrying a
## reason that says so, and a late completion for the same id is dropped by the
## once-only guard rather than delivered twice.
func test_a_stalled_oracle_completes_the_request_once_with_a_timeout_reason() -> void:
	_stalled = StalledServer.new()
	var port := _stalled.listen()
	assert_int(port).is_greater(0)
	var client := auto_free(ConversationClient.new()) as ConversationClient
	add_child(client)
	client.configure("http://127.0.0.1:%d" % port, "world-1", "")
	client.request_timeout_s = 0.2
	client.conversation_completed.connect(_collect_and_replay_late.bind(client))

	assert_bool(client.request("conversation:t", {"message": "hi"})).is_true()
	_stale_request = client._pending["conversation:t"] as HTTPRequest
	for _i in 100:
		_stalled.drain()
		await get_tree().create_timer(0.05).timeout
		if not _completions.is_empty():
			break

	assert_int(_stalled.connection_count()).is_equal(1)
	assert_bool(_replayed).is_true()
	assert_int(_completions.size()).is_equal(1)
	var completion := _completions[0]
	assert_dict(completion["document"] as Dictionary).is_empty()
	assert_str(completion["reason"] as String).contains("did not answer")
	assert_str(completion["reason"] as String).not_contains("could not be reached")
	assert_dict(client._pending).is_empty()


## The panel is freed with a visible reason, and the player can ask again.
func test_a_stalled_oracle_frees_the_conversation_panel_with_a_visible_notice() -> void:
	var screen := _open_against_stalled_oracle()
	_arena.conversation_client.request_timeout_s = 0.2
	var message := screen.get_node("Panel/Message") as LineEdit
	var send := screen.get_node("Panel/Send") as Button
	message.text = "Hello, Oreni."

	assert_bool(screen.submit_text()).is_true()
	assert_bool(screen._awaiting_result()).is_true()
	assert_bool(message.editable).is_false()
	assert_bool(send.disabled).is_true()
	for _i in 100:
		_stalled.drain()
		await get_tree().create_timer(0.05).timeout
		if not screen._awaiting_result():
			break

	assert_int(_stalled.connection_count()).is_equal(1)
	assert_bool(screen._awaiting_result()).is_false()
	assert_bool(screen.is_open()).is_true()
	assert_bool(message.editable).is_true()
	assert_bool(send.disabled).is_false()
	assert_str(screen._status.text).contains("did not answer")
	assert_array(screen._history).is_empty()
	assert_dict(_arena.conversation_flow._pending_conversations).is_empty()
	message.text = "Hello again."
	assert_bool(screen.submit_text()).is_true()
	assert_bool(screen._awaiting_result()).is_true()
	_arena.conversation_client.cancel_all()


## The remote leg has silent drops that never reach the HTTP client, so the
## panel states its own bound. HTTP timeout left at its default: only the
## panel's tick count can fire here.
func test_a_reply_that_never_comes_frees_the_panel_after_the_stated_tick_bound() -> void:
	var screen := _open_against_stalled_oracle()
	var message := screen.get_node("Panel/Message") as LineEdit
	var send := screen.get_node("Panel/Send") as Button
	message.text = "Hello, Oreni."
	assert_bool(screen.submit_text()).is_true()
	var old_id := screen._pending_request_id

	for _i in ConversationScreen.REPLY_WAIT_TICKS - 1:
		screen._physics_process(1.0 / 60.0)
	assert_bool(screen._awaiting_result()).is_true()
	assert_bool(message.editable).is_false()
	assert_bool(send.disabled).is_true()

	screen._physics_process(1.0 / 60.0)
	assert_bool(screen._awaiting_result()).is_false()
	assert_bool(message.editable).is_true()
	assert_bool(send.disabled).is_false()
	assert_str(screen._status.text).is_equal(ConversationScreen.NO_REPLY_TEXT)
	assert_bool(screen.is_open()).is_true()

	screen.receive_result(old_id, "persona:0:0", "Oreni", "late line", [], "")
	assert_array(screen._history).is_empty()
	assert_str(screen._status.text).is_equal(ConversationScreen.NO_REPLY_TEXT)
	_arena.conversation_client.cancel_all()


## A result that arrives in time clears the count, and a finished wait never
## counts again: nothing overwrites what the result said.
func test_a_delivered_result_clears_the_wait_count() -> void:
	var screen := _open_against_stalled_oracle()
	var message := screen.get_node("Panel/Message") as LineEdit
	message.text = "Hello, Oreni."
	assert_bool(screen.submit_text()).is_true()
	for _i in 10:
		screen._physics_process(1.0 / 60.0)

	screen.receive_result(screen._pending_request_id, "", "", "", [], "boom")

	assert_int(screen._ticks_waiting).is_equal(0)
	assert_str(screen._status.text).is_equal("boom")
	for _i in 5000:
		screen._physics_process(1.0 / 60.0)
	assert_str(screen._status.text).is_equal("boom")
	_arena.conversation_client.cancel_all()


## The panel gives the oracle's own bound room to answer first, plus the two RPC
## legs, so its fallback never pre-empts a reason the oracle path would show.
func test_the_panel_bound_outlasts_the_oracle_bound() -> void:
	var oracle_ticks := (
		ConversationClient.ORACLE_CONVERSATION_TIMEOUT_S * Engine.physics_ticks_per_second
	)

	assert_float(float(ConversationScreen.REPLY_WAIT_TICKS)).is_greater(oracle_ticks)


## Points the arena's conversation client at a host that never answers and opens
## the panel on the fixture NPC.
func _open_against_stalled_oracle() -> ConversationScreen:
	_stalled = StalledServer.new()
	var port := _stalled.listen()
	assert_int(port).is_greater(0)
	_arena.conversation_client.configure("http://127.0.0.1:%d" % port, "world-1", "")
	assert_bool(_player.open_conversation()).is_true()
	var screen := _player.screens.conversation_screen()
	assert_object(screen).is_not_null()
	return screen


## Records each completion and, on the first, replays a late success for the
## same id through the real handler. `queue_free()` only frees at end of frame,
## so the captured request is still valid here.
func _collect_and_replay_late(
	request_id: String, document: Dictionary, reason: String, client: ConversationClient
) -> void:
	_completions.append({"id": request_id, "document": document, "reason": reason})
	if _replayed:
		return
	_replayed = true
	client._on_request_completed(
		request_id,
		_stale_request,
		HTTPRequest.RESULT_SUCCESS,
		OracleHttp.HTTP_OK,
		PackedStringArray(),
		'{"response": "late"}'.to_utf8_buffer()
	)
