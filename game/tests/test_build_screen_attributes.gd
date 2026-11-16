extends GdUnitTestSuite

## The attributes section of the build screen (RFC 0017 B2, #1067): six rows in the
## glossary's order, the points to place, one Place button each, the status line
## that says why a button is shut, and the body held while the screen is open
## outside a fight. The authority's rules are `test_run_placement.gd`'s; here is
## what the screen shows of them. The clock behind `RunPlacement` is a test-owned
## integer, so no case sleeps.

const ACTOR := "player:built"
const SEED := 20261115

var _arena: Arena
var _player: PlayerActor
var _peer: LinkSupport.StubPeer
var _clock_ms := 1000
var _stages: Array = []
var _asked: Array = []


func before_test() -> void:
	SkillLedger.clear()
	EventSink.clear()
	_clock_ms = 1000
	_stages = []
	_asked = []
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(SEED)
	_player = auto_free(TestSupport.make_player(ACTOR))
	_arena.actors.add_child(_player, true)


func after_test() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_oracle_link_idle(self)
	TestSupport.assert_input_flag_clear(self)


## Three points awarded, the baseline stored, the link up and the clock the test's.
func _ready_body(level_ups := 1, layer := {}) -> void:
	LedgerSupport.award_and_store_baseline(_arena, ACTOR, level_ups, layer)
	LinkSupport.connect_oracle_link()
	_arena.run_placement._now_ms = func() -> int: return _clock_ms
	_arena.run_placement.stage_reached.connect(
		func(_actor: String, stage: String, _reason: String) -> void: _stages.append(stage)
	)


func _open() -> BuildScreen:
	var screen := await LedgerSupport.open_build_screen(self, _player)
	return screen


func _section(screen: BuildScreen) -> AttributeSection:
	return screen.attribute_section()


func _place(screen: BuildScreen, attribute: String) -> void:
	_section(screen).button_for(attribute).pressed.emit()


func _poll(at_ms: int) -> void:
	_clock_ms = at_ms
	_arena.run_placement._physics_process(0.0)


func _all_disabled(screen: BuildScreen) -> bool:
	for key: String in AttributeReadout.keys():
		if not _section(screen).button_for(key).disabled:
			return false
	return true


func _any_enabled(screen: BuildScreen) -> bool:
	for key: String in AttributeReadout.keys():
		if not _section(screen).button_for(key).disabled:
			return true
	return false


func _lines(screen: BuildScreen) -> PackedStringArray:
	return screen._content.text.split("\n")


# --- host and header -----------------------------------------------------------


func test_the_section_lists_six_rows_in_glossary_order_with_their_three_numbers() -> void:
	_ready_body(1, {"str": 5})
	_player.attributes = {
		"str": 57.0, "dex": 50.0, "wis": 50.0, "cha": 50.0, "con": 50.0, "lck": 50.0
	}
	var screen := await _open()

	assert_str(_section(screen).row_text("str")).is_equal("Strength: 57\nfrom play 52, placed 5")
	assert_str(_section(screen).row_text("dex")).is_equal("Dexterity: 50\nfrom play 50, placed 0")
	var order: Array = []
	for row: Node in _section(screen).get_children():
		if row.name.begins_with("Row_"):
			order.append(String(row.name).trim_prefix("Row_"))
	assert_array(order).is_equal(["str", "dex", "wis", "cha", "con", "lck"])
	assert_str(_section(screen).row_text("lck")).starts_with("Luck: ")


func test_the_heading_reads_this_bodys_ledger_and_the_summary_lists_no_points() -> void:
	_ready_body()
	var late := TestSupport.add_player_to_arena(self, _arena, "player:late")
	var screen := await _open()

	assert_str(_section(screen).heading_text()).is_equal("Attribute points to place: 3")
	var late_screen := late.screens.build_screen()
	late_screen.open()
	await get_tree().process_frame
	assert_str(late_screen.attribute_section().heading_text()).is_equal(
		"Attribute points to place: 0"
	)
	for body: PlayerActor in [_player, late]:
		for line: String in _arena.run_state.build_summary(body):
			assert_str(line).not_contains("Attribute points")


func test_the_header_line_gains_the_count_only_when_there_are_points() -> void:
	_ready_body()
	var screen := await _open()

	assert_str(_lines(screen)[0]).is_equal("BUILD")
	assert_str(_lines(screen)[2]).ends_with("   •   3 attribute point(s)")

	AttributePoints.spend(_arena.run_state.attribute_points, ACTOR, 3)
	screen.refresh()

	assert_str(_lines(screen)[2]).ends_with(" ember(s)")
	assert_str(_lines(screen)[2]).not_contains("attribute point")
	assert_str(_lines(screen)[0]).is_equal("BUILD")


func test_the_section_adds_no_sigil_view() -> void:
	_ready_body()
	var screen := await _open()

	var sigils := _section(screen).find_children("*", "SigilView", true, false)

	assert_array(sigils).is_empty()


# --- Place enablement and the status line --------------------------------------


func test_with_points_and_a_baseline_every_place_is_enabled_and_the_status_is_empty() -> void:
	_ready_body()
	var screen := await _open()

	for key: String in AttributeReadout.keys():
		assert_bool(_section(screen).button_for(key).disabled).is_false()
		assert_str(_section(screen).button_for(key).text).is_equal("Place")
	assert_str(_section(screen).status_text()).is_empty()


func test_with_no_points_every_place_is_disabled_and_there_is_no_status_line() -> void:
	_ready_body(0)
	var screen := await _open()

	assert_bool(_all_disabled(screen)).is_true()
	assert_str(_section(screen).status_text()).is_empty()


func test_an_attribute_at_its_limit_reads_at_limit_and_the_rest_stay_enabled() -> void:
	_ready_body(1, {"str": ContractAttributeChecks.PLACED_CEILING})
	var screen := await _open()

	assert_str(_section(screen).button_for("str").text).is_equal("At limit")
	assert_bool(_section(screen).button_for("str").disabled).is_true()
	assert_bool(_section(screen).button_for("dex").disabled).is_false()


func test_with_the_link_off_the_numbers_show_and_one_plain_line_says_why() -> void:
	LedgerSupport.award_and_store_baseline(_arena, ACTOR)
	var screen := await _open()

	assert_bool(_all_disabled(screen)).is_true()
	assert_str(_section(screen).status_text()).is_equal("Placing points needs the game server.")
	assert_str(_section(screen).row_text("str")).starts_with("Strength: ")
	assert_int(PlacedLayer.total_for(_arena.run_state.placed_layers, ACTOR)).is_equal(0)
	assert_int(AttributePoints.unspent_for(_arena.run_state.attribute_points, ACTOR)).is_equal(3)


func test_with_no_baseline_the_status_says_the_game_server_has_not_reported() -> void:
	AttributePoints.award(_arena.run_state.attribute_points, ACTOR)
	LinkSupport.connect_oracle_link()
	var screen := await _open()

	assert_bool(_all_disabled(screen)).is_true()
	assert_str(_section(screen).status_text()).is_equal(
		"Waiting for the game server to report your points."
	)


func test_pressing_place_sends_one_frame_disables_every_button_and_shows_the_waiting_line() -> void:
	_ready_body()
	var screen := await _open()

	_place(screen, "dex")

	assert_array(_frames()).has_size(1)
	assert_int(int(_frames()[0]["payload"]["points"])).is_equal(1)
	assert_bool(_all_disabled(screen)).is_true()
	assert_str(_section(screen).status_text()).is_equal(AttributeReadout.WAITING_TEXT)


func test_the_ack_and_the_answering_refresh_update_the_shown_numbers() -> void:
	_ready_body()
	var screen := await _open()
	_place(screen, "dex")
	_frames()

	LinkSupport.deliver_placed_refresh(
		_peer,
		ACTOR,
		{"dex": 1},
		true,
		{"dex": 51.0, "str": 50.0, "wis": 50.0, "cha": 50.0, "con": 50.0, "lck": 50.0}
	)
	await get_tree().process_frame

	assert_str(_section(screen).heading_text()).is_equal("Attribute points to place: 2")
	assert_str(_section(screen).row_text("dex")).is_equal("Dexterity: 51\nfrom play 50, placed 1")
	assert_bool(_any_enabled(screen)).is_true()
	assert_str(_section(screen).status_text()).is_empty()


func test_an_unchanged_layer_shows_the_not_placed_line_and_re_enables() -> void:
	_ready_body()
	var screen := await _open()
	_place(screen, "dex")
	_frames()

	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"dex": 0})
	await get_tree().process_frame

	assert_str(_section(screen).status_text()).is_equal("The point was not placed.")
	assert_bool(_any_enabled(screen)).is_true()


func test_a_refused_press_shows_the_reason_and_an_unknown_stage_is_ignored() -> void:
	_ready_body()
	var screen := await _open()
	_place(screen, "dex")
	_frames()
	_place(screen, "str")
	assert_str(_section(screen).status_text()).is_equal(AttributeReadout.WAITING_TEXT)

	screen.resolve_placement("nonsense", "")

	assert_str(_section(screen).status_text()).is_equal(AttributeReadout.WAITING_TEXT)
	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"dex": 0})
	screen.resolve_placement(RunPlacement.STAGE_REFUSED, RunPlacement.REASON_AT_LIMIT)
	assert_str(_section(screen).status_text()).is_equal(
		RunPlacement.refusal_text(RunPlacement.REASON_AT_LIMIT)
	)


func test_a_timed_out_stage_with_no_hold_in_force_shows_the_no_reply_line() -> void:
	_ready_body()
	var screen := await _open()

	screen.resolve_placement(RunPlacement.STAGE_TIMED_OUT, "")

	assert_str(_section(screen).status_text()).is_equal(AttributeReadout.NO_REPLY_TEXT)


# --- the holds on screen -------------------------------------------------------


func test_the_no_ack_hold_reads_unacked_then_waiting_then_the_no_reply_line() -> void:
	_ready_body()
	var screen := await _open()
	_place(screen, "dex")
	_frames()

	_poll(1000 + RunPlacement.PLACEMENT_WAIT_MS)
	screen.refresh()

	assert_array(_stages).is_equal([RunPlacement.STAGE_TIMED_OUT])
	assert_str(_section(screen).status_text()).is_equal(
		RunPlacement.refusal_text(RunPlacement.REASON_UNACKED)
	)
	assert_bool(_all_disabled(screen)).is_true()

	LinkSupport.cover_run_start(_peer)
	screen.refresh()
	assert_str(_section(screen).status_text()).is_equal(AttributeReadout.WAITING_TEXT)
	assert_bool(_all_disabled(screen)).is_true()

	_poll(_clock_ms + 1)
	_poll(_clock_ms + RunPlacement.SETTLE_MS)
	screen.refresh()

	assert_str(_section(screen).status_text()).is_equal(AttributeReadout.NO_REPLY_TEXT)
	assert_bool(_any_enabled(screen)).is_true()


# --- a fight and the opening rule ---------------------------------------------


func test_a_fight_does_not_stop_the_screen_opening_and_shuts_every_place() -> void:
	_ready_body()
	LinkSupport.start_hostile_fight(self, _arena, _player)
	await TestSupport.advance_one_physics_frame(self)

	var screen := _player.screens.build_screen()
	screen.toggle()
	await get_tree().process_frame

	assert_bool(screen.visible).is_true()
	assert_bool(_all_disabled(screen)).is_true()
	assert_str(_section(screen).status_text()).is_equal("You cannot place points during a fight.")
	assert_str(_section(screen).row_text("str")).starts_with("Strength: ")


func test_a_fight_starting_while_the_screen_is_open_flips_the_state_and_ending_flips_it_back(
) -> void:
	_ready_body()
	var screen := await _open()
	assert_bool(_any_enabled(screen)).is_true()

	var enemy := LinkSupport.start_hostile_fight(self, _arena, _player)
	await TestSupport.advance_one_physics_frame(self)
	await get_tree().process_frame

	assert_bool(screen.visible).is_true()
	assert_bool(_all_disabled(screen)).is_true()
	assert_str(_section(screen).status_text()).is_equal(
		RunPlacement.refusal_text(RunPlacement.REASON_IN_FIGHT)
	)

	LinkSupport.end_hostile_fight(enemy)
	await TestSupport.advance_one_physics_frame(self)
	await get_tree().process_frame

	assert_bool(_any_enabled(screen)).is_true()
	assert_str(_section(screen).status_text()).is_empty()


# --- a client's own wait -------------------------------------------------------


func test_a_clients_own_wait_ends_at_its_bound_and_not_before() -> void:
	_ready_body()
	_arena.set_multiplayer_authority(2)
	var screen := await _open()
	var section := _section(screen)
	section._now_ms = func() -> int: return _clock_ms
	section._request = func(actor_id: String, attribute: String) -> void:
		_asked.append([actor_id, attribute])
	assert_int(RunPlacement.CLIENT_WAIT_MS).is_greater_equal(
		RunPlacement.PLACEMENT_WAIT_MS + RunPlacement.REPLY_LEG_MS
	)

	section.button_for("wis").pressed.emit()

	assert_array(_asked).is_equal([[ACTOR, "wis"]])
	assert_str(section.status_text()).is_equal(AttributeReadout.WAITING_TEXT)
	assert_bool(_all_disabled(screen)).is_true()
	_clock_ms += RunPlacement.CLIENT_WAIT_MS - 1
	section._physics_process(0.0)
	assert_str(section.status_text()).is_equal(AttributeReadout.WAITING_TEXT)

	_clock_ms += 1
	section._physics_process(0.0)

	assert_str(section.status_text()).is_equal(AttributeReadout.NO_REPLY_TEXT)
	assert_bool(_any_enabled(screen)).is_true()
	_arena.set_multiplayer_authority(1)


func test_a_clients_screen_skips_the_link_checks_and_shows_the_hosts_reply() -> void:
	LedgerSupport.award_and_store_baseline(_arena, ACTOR)
	_arena.set_multiplayer_authority(2)
	var screen := await _open()
	assert_bool(_any_enabled(screen)).is_true()

	screen.resolve_placement(RunPlacement.STAGE_REFUSED, RunPlacement.REASON_NO_LINK)

	assert_str(_section(screen).status_text()).is_equal("Placing points needs the game server.")
	_arena.set_multiplayer_authority(1)


# --- the body is held while the screen is open ---------------------------------


func test_the_body_is_held_while_the_screen_is_open_outside_a_fight() -> void:
	_ready_body()
	_arena._floor_loaded = true
	_player.velocity = Vector2(120.0, 0.0)
	_player._physics_process(TestSupport.LINK_TICK)
	assert_vector(_player.velocity).is_equal(Vector2(120.0, 0.0))

	var screen := await _open()
	_player.movement_component.input_direction = Vector2.RIGHT
	_player._physics_process(TestSupport.LINK_TICK)

	assert_bool(_player._build_screen_holds_body(_arena)).is_true()
	assert_vector(_player.movement_component.input_direction).is_equal(Vector2.ZERO)
	assert_vector(_player.velocity).is_equal(Vector2.ZERO)
	# B still closes it while the body is held.
	TestSupport.press(self, KEY_B)
	assert_bool(screen.visible).is_false()
	assert_bool(_player._build_screen_holds_body(_arena)).is_false()
	TestSupport.release(self, KEY_B)


func test_the_screen_does_not_hold_the_body_in_a_fight() -> void:
	_ready_body()
	LinkSupport.start_hostile_fight(self, _arena, _player)
	await TestSupport.advance_one_physics_frame(self)
	var screen := _player.screens.build_screen()
	screen.toggle()

	assert_bool(screen.visible).is_true()
	assert_bool(_player._build_screen_holds_body(_arena)).is_false()


# --- a bare screen -------------------------------------------------------------


func test_sync_is_a_no_op_before_setup_and_with_no_arena() -> void:
	var bare: AttributeSection = auto_free(AttributeSection.new())
	bare.sync()
	assert_str(bare.heading_text()).is_empty()

	var screen: BuildScreen = auto_free(BuildScreen.new())
	add_child(screen)
	screen.open()
	await get_tree().process_frame
	screen._process(0.0)

	assert_str(screen.attribute_section().heading_text()).is_empty()
	assert_str(screen.attribute_section().status_text()).is_empty()


func _frames() -> Array:
	OracleLink.poll(TestSupport.LINK_TICK)
	return LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_PLACEMENT)
