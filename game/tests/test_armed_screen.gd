extends GdUnitTestSuite

## The Armed screen (RFC 0016 B2): the body's held skills, armed ones first in fire
## order, with Arm, Disarm, Up, Down and Prev/Next. It opens only when the body is
## eligible and no other modal is up, closes itself when a fight starts, sends the
## whole new list through `RunArmed` (applied at once on the authority), and
## stays plain-register (D-CARD). A bare authority arena on floor zero, the body in
## the hub, as `test_account_screen.gd` builds it.

const ACTOR := "player:armscreen"
const SEED := 20261115
const FAR := Vector2(9000.0, 0.0)

var _arena: Arena
var _player: PlayerActor
var _screen: ArmedScreen
var _net: NetLoopback = null
var _client_body: PlayerActor = null
var _guest: PlayerActor = null


func before_test() -> void:
	SkillLedger.clear()
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(SEED)
	_arena.build_floor(TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0))
	_player = TestSupport.add_player_to_arena(self, _arena, ACTOR)
	_player.global_position = _arena.floor_state.entry_room_center()
	_screen = _player.screens.armed_screen()
	assert_object(_screen).is_not_null()


## The screen queue-frees its children on each rebuild, so the frame must drain.
func after_test() -> void:
	if _net != null:
		_net.teardown()
		_net = null
	await get_tree().process_frame
	await get_tree().process_frame
	SkillLedger.clear()
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


## Forms the hand first (cap 2 at level 1), then grants `count` skills, so the
## first two are armed and the rest held unarmed.
func _grant_many(count: int) -> void:
	_arena.run_state._seed_armed_for(_player)
	for index: int in count:
		LedgerSupport.grant_skill(self, ACTOR, "skill:s%d" % index, 0.0)


func _armed() -> Array:
	return ArmedHand.ids_for(_arena.run_state.armed_hands, ACTOR)


func _all_text(node: Node) -> Array[String]:
	var texts: Array[String] = []
	for child: Node in node.get_children():
		if child is Label:
			texts.append((child as Label).text)
		elif child is Button:
			texts.append((child as Button).text)
		texts.append_array(_all_text(child))
	return texts


func test_the_screen_opens_for_an_eligible_body() -> void:
	_grant_many(2)
	assert_bool(_screen.open()).is_true()
	assert_bool(_screen.is_open()).is_true()
	assert_bool(_player.screens.is_armed_screen_open()).is_true()


func test_the_screen_is_refused_during_a_fight() -> void:
	_grant_many(2)
	_arena.turn_controller.enabled = true
	var fight := TestSupport.make_combat_arena(_arena, _player)
	auto_free(fight["enemy"])
	assert_bool(_screen.open()).is_false()
	assert_bool(_screen.is_open()).is_false()


func test_the_screen_is_refused_for_a_dead_body() -> void:
	_grant_many(2)
	_player.is_dead = true
	assert_bool(_screen.open()).is_false()


func test_an_open_screen_closes_itself_when_a_fight_starts() -> void:
	_grant_many(2)
	_screen.open()
	_arena.turn_controller.enabled = true
	var fight := TestSupport.make_combat_arena(_arena, _player)
	auto_free(fight["enemy"])
	_screen._process(0.0)
	assert_bool(_screen.is_open()).is_false()


func test_toggle_opens_then_closes() -> void:
	_grant_many(2)
	assert_bool(_screen.toggle()).is_true()
	assert_bool(_screen.is_open()).is_true()
	assert_bool(_screen.toggle()).is_true()
	assert_bool(_screen.is_open()).is_false()


func test_armed_rows_come_first_in_fire_order() -> void:
	_grant_many(3)
	_screen.open()
	assert_array(_screen.row_ids()).is_equal(["skill:s0", "skill:s1", "skill:s2"])
	_screen.choose_move("skill:s1", -1)
	assert_array(_screen.row_ids()).is_equal(["skill:s1", "skill:s0", "skill:s2"])


func test_arm_is_disabled_at_the_cap_and_arm_sends_the_list() -> void:
	_grant_many(3)
	_screen.open()
	assert_bool(_screen.button_for("skill:s2", "arm").disabled).is_true()
	assert_bool(_screen.choose_disarm("skill:s0")).is_true()
	assert_array(_armed()).is_equal(["skill:s1"])
	assert_bool(_screen.choose_arm("skill:s2")).is_true()
	assert_array(_armed()).is_equal(["skill:s1", "skill:s2"])


func test_up_and_down_are_disabled_at_the_ends_of_the_armed_list() -> void:
	_grant_many(2)
	_screen.open()
	assert_bool(_screen.button_for("skill:s0", "up").disabled).is_true()
	assert_bool(_screen.button_for("skill:s1", "down").disabled).is_true()
	assert_bool(_screen.button_for("skill:s0", "down").disabled).is_false()


func test_a_move_of_an_unarmed_or_edge_skill_changes_nothing() -> void:
	_grant_many(3)
	_screen.open()
	assert_bool(_screen.choose_move("skill:s2", -1)).is_false()
	assert_bool(_screen.choose_move("skill:s0", -1)).is_false()
	assert_array(_armed()).is_equal(["skill:s0", "skill:s1"])


func test_a_refusal_shows_the_plain_line_and_the_authoritys_list() -> void:
	if not await _open_net():
		return
	_net.server_arena.run_state._seed_armed_for(_guest)
	for index: int in 3:
		LedgerSupport.grant_skill(self, _client_body.actor_id, "skill:s%d" % index, 0.0)
	await _net.pump_until(
		func() -> bool:
			return (
				(
					ArmedHand
					. ids_for(_net.client_arena.run_state.armed_hands, _client_body.actor_id)
					. size()
				)
				== 2
			)
	)
	var screen := _client_body.screens.armed_screen()
	assert_bool(screen.open()).is_true()
	assert_bool(screen._submit(["skill:s0", "skill:s1", "skill:s2"])).is_true()
	await _net.pump_until(func() -> bool: return screen.status_text() == "You can arm at most 2.")
	assert_str(screen.status_text()).is_equal("You can arm at most 2.")
	assert_array(screen.row_ids()).is_equal(["skill:s0", "skill:s1", "skill:s2"])
	(
		assert_array(ArmedHand.ids_for(_net.server_arena.run_state.armed_hands, _guest.actor_id))
		. is_equal(["skill:s0", "skill:s1"])
	)


func test_paging_shows_nine_skills_across_three_pages() -> void:
	_grant_many(9)
	_screen.open()
	assert_int(_screen.page_count()).is_equal(3)
	assert_array(_screen.row_ids()).has_size(4)
	assert_bool(_screen.choose_page(1)).is_true()
	assert_int(_screen.page()).is_equal(1)
	assert_bool(_screen.choose_page(-1)).is_true()
	assert_int(_screen.page()).is_equal(0)


func test_the_armed_screen_freezes_the_player() -> void:
	_grant_many(2)
	_screen.open()
	assert_bool(_player.screens.is_armed_screen_open()).is_true()
	# Other screens wait behind it: the armed screen counts as a modal to them.
	assert_bool(_player.is_other_modal_open()).is_true()


func test_every_user_visible_string_is_plain_register() -> void:
	_grant_many(3)
	_screen.open()
	var texts := _all_text(_screen)
	assert_array(texts).is_not_empty()
	for text: String in texts:
		for banned: String in ["[", "]", "{", "}", '"']:
			assert_bool(text.contains(banned)).is_false()
		assert_bool(text.to_lower().contains("slot")).is_false()


func _open_net() -> bool:
	_net = NetLoopback.new(get_tree())
	_client_body = await _net.spawn_client_owned_player() as PlayerActor
	assert_object(_client_body).override_failure_message("the client never spawned").is_not_null()
	if _client_body == null:
		return false
	_guest = _net.server_arena.actor_for_peer(_net.client_api.get_unique_id())
	assert_object(_guest).is_not_null()
	_net.client_arena._floor_loaded = true
	_net.server_arena.run_state.start_run(SEED)
	return _guest != null
