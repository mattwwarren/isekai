extends GdUnitTestSuite

# The downed result, end to end (RFC 0015 D3, #988): the authority stamps each
# action's result onto the body's `DownedResultComponent`, the panel draws it
# under the options, and a client reads the same replicated entry. The pure
# formatter is `test_downed_result.gd`.
#
# Setup mirrors `test_downed_panel.gd`; the shared panel opener, skill-name
# grant and slot seeder come from `LedgerSupport`.

const _KILLING_BLOW := 1.0e6
const _KILLER_ID := "enemy:downer"

var _arena: Arena
var _player: PlayerActor
var _panel_frames: Array = []
var _recorder: LedgerSupport.PanelRecorder


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_panel_frames = []
	_recorder = LedgerSupport.PanelRecorder.new(_panel_frames)
	_recorder.attach()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO


func after_test() -> void:
	_recorder.detach()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _stamped() -> Dictionary:
	return DownedResultComponent.current(_player)


## Each option stamps its result on the authority, under the body's serial. One
## fresh body per option: a shared body carries its spent ceiling into the next
## downing and changes what the next option can cover.
func _assert_option_stamps(option: String) -> void:
	# Aggress is offered only while a living downer remains (#987).
	auto_free(TestSupport.add_enemy_to_arena(_arena, _KILLER_ID, Vector2(30.0, 0.0)))
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	_arena.turn_controller.request_downed_action(_player.actor_id, option)
	var entry := _stamped()
	assert_str(str(entry.get("option", ""))).is_equal(option)
	assert_int(int(entry.get("n", -1))).is_equal(_player._downed_panel_attempts)
	assert_bool(["success", "fail"].has(str(entry.get("outcome", "")))).is_true()


func test_struggle_stamps_its_result_on_the_authority() -> void:
	_assert_option_stamps("struggle")


func test_aggress_stamps_its_result_on_the_authority() -> void:
	_assert_option_stamps("aggress")


func test_escape_stamps_its_result_on_the_authority() -> void:
	_assert_option_stamps("escape")


func test_call_out_stamps_its_result_on_the_authority() -> void:
	_assert_option_stamps("call_out")


## The serial is the attempt count: the second action's entry is numbered on.
func test_the_serial_is_the_attempt_count() -> void:
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	_arena.turn_controller.request_downed_action(_player.actor_id, "struggle")
	assert_int(int(_stamped()["n"])).is_equal(1)
	if _player.is_downed:
		_arena.turn_controller.request_downed_action(_player.actor_id, "struggle")
		assert_int(int(_stamped()["n"])).is_equal(2)


## A named skill payment stamps the display name the ledger holds.
func test_a_named_skill_payment_stamps_the_skill_name() -> void:
	var params := _player.downed_panel_params
	params.aggress_cost = 50.0
	LedgerSupport.grant_skill(self, _player.actor_id, "skill:tide", 90.0, "Tide Step")
	auto_free(TestSupport.add_enemy_to_arena(_arena, _KILLER_ID, Vector2(30.0, 0.0)))
	TestSupport.down_player(self, _player, 40.0)
	_arena.turn_controller.request_downed_action(_player.actor_id, "aggress", "skill", "skill:tide")
	var entry := _stamped()
	assert_str(str(entry.get("paid_with", ""))).is_equal("skill")
	assert_str(str(entry.get("skill", ""))).is_equal("Tide Step")


## A scar payment stamps the scar payer.
func test_a_scar_payment_stamps_the_scar() -> void:
	auto_free(TestSupport.add_enemy_to_arena(_arena, _KILLER_ID, Vector2(30.0, 0.0)))
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	_arena.turn_controller.request_downed_action(_player.actor_id, "aggress", "scar")
	assert_str(str(_stamped().get("paid_with", ""))).is_equal("scar")


## A refused request, from a body not downed, stamps nothing and leaves the
## attempt counter where it was.
func test_a_refused_request_stamps_nothing() -> void:
	_arena.turn_controller.request_downed_action(_player.actor_id, "struggle")
	assert_bool(_stamped().is_empty()).is_true()
	assert_int(_player._downed_panel_attempts).is_equal(0)


## Let go stamps nothing; it is not a panel result.
func test_let_go_stamps_nothing() -> void:
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	_arena.turn_controller.request_downed_action(_player.actor_id, "let_go")
	assert_bool(_stamped().is_empty()).is_true()


## A new downing clears the previous result, even with no death between them.
func test_a_new_downing_clears_the_previous_result() -> void:
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	_arena.turn_controller.request_downed_action(_player.actor_id, "struggle")
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	assert_bool(_stamped().is_empty()).is_true()


## Rebirth clears the result too.
func test_rebirth_clears_the_result() -> void:
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	_arena.turn_controller.request_downed_action(_player.actor_id, "struggle")
	_arena.game_over._settle_one_death(_player)
	assert_bool(_stamped().is_empty()).is_true()


## The panel draws the result line the replicated entry names, and keeps it
## across frames until the next action.
func test_the_panel_shows_the_result_line_across_frames() -> void:
	var panel := LedgerSupport.open_downed_panel(self, _player)
	_arena.turn_controller.request_downed_action(_player.actor_id, "escape")
	panel._process(0.0)
	var expected := DownedResult.line(_stamped())
	assert_bool(expected.is_empty()).is_false()
	assert_str(panel.result_text()).is_equal(expected)
	panel._process(0.0)
	assert_str(panel.result_text()).is_equal(expected)


## A downing opens with an empty result line.
func test_the_next_downing_opens_with_an_empty_result_line() -> void:
	var panel := LedgerSupport.open_downed_panel(self, _player)
	_arena.turn_controller.request_downed_action(_player.actor_id, "escape")
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	panel._process(0.0)
	assert_str(panel.result_text()).is_equal("")


## The player scene carries the component as a child, and `PlayerActor` itself
## gained no `downed_result` property (R4).
func test_the_component_is_a_child_and_the_actor_has_no_downed_result() -> void:
	(
		assert_bool(_player.get_node_or_null("DownedResultComponent") is DownedResultComponent)
		. is_true()
	)
	assert_bool("downed_result" in _player).is_false()


## The result label stays inside the panel and inside the 1152x648 floor, with
## the keep row hidden, and the options keep their y.
func test_the_result_label_lies_inside_the_panel() -> void:
	var panel := LedgerSupport.open_downed_panel(self, _player)
	assert_float(panel._options_row.position.y).is_equal_approx(86.0, 0.001)
	assert_float(panel._result.position.y + panel._result.size.y).is_less_equal(panel._panel.size.y)
	assert_float(panel._result.position.y).is_greater_equal(
		panel._options_row.position.y + DownedPanel.BUTTON_HEIGHT_PX
	)
	assert_float(panel._panel.position.y + panel._panel.size.y).is_less_equal(648.0)


## Client: the body's `DownedResultComponent` arrives on the client and matches
## the server's, and the client panel draws the same line.
func test_a_client_reads_the_same_result_as_the_authority() -> void:
	var net := NetLoopback.new(get_tree())
	var client_body := await net.spawn_client_owned_player()
	assert_bool(client_body != null).is_true()
	if client_body == null:
		net.teardown()
		return
	var client_peer_id := net.client_api.get_unique_id()
	var server_body := net.server_arena.actor_for_peer(client_peer_id) as PlayerActor
	assert_bool(server_body != null).is_true()
	if server_body == null:
		net.teardown()
		return

	net.server_arena.run_state.start_run(4242)
	server_body.hp_max = TestSupport.ROOMY_CEILING
	server_body.hp = TestSupport.ROOMY_CEILING
	server_body.take_damage(_KILLING_BLOW, _KILLER_ID)
	assert_bool(server_body.is_downed).is_true()

	net.client_arena.turn_controller.request_downed_action.rpc_id(
		1, server_body.actor_id, "struggle"
	)
	await net.pump_until(
		func() -> bool: return not DownedResultComponent.current(server_body).is_empty()
	)
	var server_entry := DownedResultComponent.current(server_body)
	await net.pump_until(
		func() -> bool: return DownedResultComponent.current(client_body) == server_entry
	)
	assert_bool(DownedResultComponent.current(client_body) == server_entry).is_true()

	net.teardown()
