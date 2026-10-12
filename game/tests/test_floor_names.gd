extends GdUnitTestSuite

## The named floor (RFC 0010 B2, #535): a floor document's optional `name` (A3)
## shows beside the floor number on the four surfaces that say `Floor %d` — the
## run-event screen's status, the build screen, the game-over screen and the death
## overlay — through one formatter, `FloorState.with_name`. An unnamed floor
## (rotation zero, a floor the previous run never reached, every offline floor)
## reads exactly as it did before, byte for byte (R3). The named document is the
## recorded fixture `contract/fixtures/floor/valid/06_floor_with_name.json`.

const NAMED_FLOOR := "fixtures/floor/valid/06_floor_with_name.json"
const NAME := "The Lantern Stair"
const SEED := 20261011

var _arena: Arena
var _player: PlayerActor
var _net: TestSupport.NetLoopback = null


func before_test() -> void:
	SkillLedger.clear()
	EventSink.clear()
	GameBootstrap.suppress_intro = false
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(SEED)
	_arena.run_state.upgrade_points = 1
	_arena.run_state.embers = 1
	_player = TestSupport.add_player_to_arena(self, _arena, "player:named")


func after_test() -> void:
	if _net != null:
		_net.teardown()
	_net = null
	await get_tree().process_frame
	await get_tree().process_frame
	SkillLedger.clear()
	EventSink.clear()
	GameBootstrap.suppress_intro = false
	TestSupport.assert_input_flag_clear(self)


func test_with_name_appends_a_name_and_leaves_an_absent_one_alone() -> void:
	assert_str(FloorState.with_name("Floor 3", "")).is_equal("Floor 3")
	assert_str(FloorState.with_name("Floor 3", NAME)).is_equal("Floor 3 — The Lantern Stair")
	assert_str(FloorState.with_name("Floor 3", "   ")).is_equal("Floor 3")
	assert_str(FloorState.with_name("floor 3", " %s " % NAME)).is_equal(
		"floor 3 — The Lantern Stair"
	)


func test_the_run_event_status_names_a_named_floor_and_is_unchanged_on_an_unnamed_one() -> void:
	_build_unnamed_floor_zero()
	var screen := _player.screens.run_event_screen()
	assert_str(screen._status_text()).is_equal("Floor 0   •   1 build point(s)   •   1 ember(s)")

	_build_named_floor()

	assert_str(screen._status_text()).is_equal(
		"Floor 7 — The Lantern Stair   •   1 build point(s)   •   1 ember(s)"
	)


func test_the_build_screen_names_a_named_floor_and_is_unchanged_on_an_unnamed_one() -> void:
	_build_unnamed_floor_zero()
	var screen := _player.screens.build_screen()
	screen.refresh()
	var status := (
		"Floor 0   •   Level 1   •   0/%d XP   •   1 point(s)   •   1 ember(s)"
		% [_arena.run_level_up.xp_to_next_level()]
	)
	assert_str(_build_status_line(screen)).is_equal(status)

	_build_named_floor()
	screen.refresh()

	assert_str(_build_status_line(screen)).is_equal(
		status.replace("Floor 0", "Floor 7 — The Lantern Stair")
	)


func test_the_game_over_status_names_the_floor_in_both_branches() -> void:
	var bare: GameOverScreen = auto_free(GameOverScreen.new())
	add_child(bare)
	bare.open(_player, "", 3)
	assert_str(bare._status_text()).is_equal("Floor 3")
	bare.open(_player, "", 3, NAME)
	assert_str(bare._status_text()).is_equal("Floor 3 — The Lantern Stair")

	var screen := _player.screens.game_over_screen()
	screen.open(_player, "", 3)
	assert_str(screen._status_text()).is_equal("Floor 3   •   Level 1   •   0 rebirth(s)")
	screen.open(_player, "", 3, NAME)
	assert_str(screen._status_text()).is_equal(
		"Floor 3 — The Lantern Stair   •   Level 1   •   0 rebirth(s)"
	)
	screen.close()


## The name is the one the body died on, taken at `open()`: a floor rebuilt
## underneath the screen afterwards does not rename it.
func test_the_game_over_name_is_captured_when_the_screen_opens() -> void:
	_build_named_floor()
	_player.is_game_over = true
	_player._watch_game_over()
	var screen := _player.screens.game_over_screen()
	assert_bool(screen.is_open()).is_true()
	var before := screen._status_text()
	assert_str(before).starts_with("Floor 7 — The Lantern Stair   •")

	_arena.floor_state.floor_doc["name"] = "Another Stair"

	assert_str(screen._status_text()).is_equal(before)
	_player.is_game_over = false
	_player._watch_game_over()


func test_the_death_overlay_names_the_floor_and_keeps_its_lowercase_label() -> void:
	var overlay := _player.screens.death_overlay()

	overlay.show_death(3)
	assert_str(_floor_label(overlay)).is_equal("floor 3")
	overlay.show_death(3, NAME)
	assert_str(_floor_label(overlay)).is_equal("floor 3 — The Lantern Stair")


## The body's own death beat reads the floor it stands on through
## `Arena.floor_name_of`.
func test_a_death_on_a_named_floor_shows_its_name_on_the_overlay() -> void:
	_build_named_floor()
	var overlay := _player.screens.death_overlay()

	_player.is_dead = true
	_player._watch_death_beat()

	assert_str(_floor_label(overlay)).is_equal("floor 7 — The Lantern Stair")
	_player.is_dead = false
	_player._watch_death_beat()


## Rotation zero and every offline floor carry no name: the generator's output is
## the index alone on every surface.
func test_a_generated_floor_has_no_name_and_shows_the_index_alone() -> void:
	_arena.build_floor(LocalFloorGenerator.build("world-1", 3, 1))

	assert_str(_arena.floor_state.floor_name()).is_empty()
	assert_str(Arena.floor_name_of(_player)).is_empty()
	assert_str(_player.screens.run_event_screen()._status_text()).starts_with("Floor 3   •")
	var overlay := _player.screens.death_overlay()
	overlay.show_death(3, Arena.floor_name_of(_player))
	assert_str(_floor_label(overlay)).is_equal("floor 3")


## A joining peer builds the floor from the document the authority sends it
## (D-JOIN), so its surfaces read the same name.
func test_a_client_that_received_the_floor_document_reads_the_same_name() -> void:
	_net = TestSupport.NetLoopback.new(get_tree())
	var port := await _net.connect_peers()
	assert_int(port).is_greater(0)
	if port <= 0:
		return
	# The client reports connected before the server has registered it, and a
	# floor built before then is sent to nobody.
	var server_api := _net.server_arena.multiplayer
	await _net.pump_until(func() -> bool: return not server_api.get_peers().is_empty())
	_net.server_arena.build_floor(_named_doc())
	await _net.pump_until(func() -> bool: return _net.client_arena.floor_state.floor_name() != "")

	assert_str(_net.client_arena.floor_state.floor_name()).is_equal(NAME)
	assert_str(Arena.floor_name_of(_net.client_arena.actors)).is_equal(NAME)
	var screen: RunEventScreen = auto_free(RunEventScreen.new())
	screen.arena = _net.client_arena
	assert_str(screen._status_text()).starts_with("Floor 7 — The Lantern Stair   •")


func test_floor_name_of_a_node_outside_an_arena_is_empty() -> void:
	var loose: Node = auto_free(Node.new())
	add_child(loose)

	assert_str(Arena.floor_name_of(loose)).is_empty()


func _build_unnamed_floor_zero() -> void:
	_arena.build_floor(TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0))
	assert_str(_arena.floor_state.floor_name()).is_empty()


func _build_named_floor() -> void:
	_arena.build_floor(_named_doc())
	assert_int(_arena.floor_index).is_equal(7)
	assert_str(_arena.floor_state.floor_name()).is_equal(NAME)


## The recorded named floor, its `_note` annotation erased: the schema has no
## such key, and a peer validates the document it is sent.
func _named_doc() -> Dictionary:
	var doc := TestSupport.make_floor_doc("%s/%s" % [ContractLoader.contract_dir(), NAMED_FLOOR])
	assert_dict(doc).is_not_empty()
	doc.erase("_note")
	return doc


## The build readout's status line: the third line, after the title and a blank.
func _build_status_line(screen: BuildScreen) -> String:
	var lines := screen._content.text.split("\n")
	return lines[2] if lines.size() > 2 else ""


func _floor_label(overlay: DeathOverlay) -> String:
	var label := overlay.get_node_or_null("FloorLabel") as Label
	assert_object(label).is_not_null()
	return label.text if label != null else ""
