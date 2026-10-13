extends GdUnitTestSuite

# #508: `SenderGuard`'s statics with no network. The loopback cases that drive
# each guarded RPC live in `test_rpc_sender_ownership.gd`.

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_a_sender_of_zero_is_never_foreign() -> void:
	assert_bool(SenderGuard.is_foreign(0, 1)).is_false()
	assert_bool(SenderGuard.is_foreign(0, 5)).is_false()


func test_the_owner_is_not_foreign() -> void:
	assert_bool(SenderGuard.is_foreign(1, 1)).is_false()
	assert_bool(SenderGuard.is_foreign(5, 5)).is_false()


func test_any_other_peer_is_foreign() -> void:
	assert_bool(SenderGuard.is_foreign(5, 1)).is_true()
	assert_bool(SenderGuard.is_foreign(1, 5)).is_true()


func test_a_claim_with_no_resolved_body_is_refused() -> void:
	assert_bool(SenderGuard.refuses_claim(null, "player:test", 7, "site")).is_true()


func test_a_claim_naming_the_senders_own_body_is_admitted() -> void:
	assert_bool(SenderGuard.refuses_claim(_player, _player.actor_id, 7, "site")).is_false()


func test_a_claim_naming_another_body_is_refused() -> void:
	assert_bool(SenderGuard.refuses_claim(_player, "player:someone-else", 7, "site")).is_true()


func test_the_refusal_line_names_the_site_the_sender_the_claim_and_the_owner() -> void:
	var line := SenderGuard.refusal_line("request_verb", 7, "player:host", 9)

	assert_str(line).starts_with("authority: refused ")
	assert_str(line).contains("request_verb")
	assert_str(line).contains("peer 7 ")
	assert_str(line).contains("named player:host,")
	assert_str(line).contains("owned by peer 9")


func test_the_refusal_line_truncates_and_escapes_the_named_id() -> void:
	var named := "player:x\nforged line" + "y".repeat(200)

	var line := SenderGuard.refusal_line("request_verb", 7, named, 9)

	assert_str(line).not_contains("\n")
	assert_str(line).contains("named %s," % named.left(64).c_escape())
	assert_str(line).not_contains("y".repeat(65))


## A direct (non-RPC) call reads a sender of 0 and is the authority's own
## process, even on a body another peer owns.
func test_a_direct_call_on_a_remote_owned_body_is_admitted() -> void:
	_player.owner_peer_id = 5

	(
		assert_bool(SenderGuard.refuses_body(_player.verb_controller, _player, "request_verb"))
		. is_false()
	)


## A controller with no `Actor` parent has nothing to act on: refused, not a
## null dereference.
func test_a_node_with_no_body_is_refused() -> void:
	assert_bool(SenderGuard.refuses_body(_player.verb_controller, null, "request_verb")).is_true()
