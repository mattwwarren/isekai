extends GdUnitTestSuite

## The capture driver's two account flags (RFC 0010 B2, #535), opt-in like
## `--taunt-frame=`. `--account-frame=N` asks, from frame N until it has asked
## once, for the shipped paragraph to be offered to the driven body: the capture is
## a suppressed launch (`play_main.gd`), which auto-dismisses and holds nothing
## (R5), so the ask lifts the auto-dismissal first and is the first offer.
## `--floor-name=<text>` names the loaded offline floor for a capture of the named
## surfaces; it writes the loaded document, never the oracle's. Both are offline
## only. Kept out of `test_play_driver_capture.gd`, which is near its line ceiling.

const PLAY_DRIVER_SCRIPT := preload("res://tools/play/play_driver.gd")
const SEED := 20261011
const NAME := "The Lantern Stair"

var _arena: Arena = null


func after_test() -> void:
	TestSupport.reset_oracle_link()
	await get_tree().process_frame
	await get_tree().process_frame
	SkillLedger.clear()
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_the_account_and_floor_name_arguments_parse_purely() -> void:
	assert_int(PLAY_DRIVER_SCRIPT.account_frame_from_argument("--account-frame=12")).is_equal(12)
	assert_int(PLAY_DRIVER_SCRIPT.account_frame_from_argument("--taunt-frame=12")).is_equal(-1)
	assert_int(PLAY_DRIVER_SCRIPT.account_frame_from_argument("")).is_equal(-1)
	assert_str(PLAY_DRIVER_SCRIPT.floor_name_from_argument("--floor-name=%s" % NAME)).is_equal(NAME)
	assert_str(PLAY_DRIVER_SCRIPT.floor_name_from_argument("--floor=3")).is_empty()
	assert_str(PLAY_DRIVER_SCRIPT.floor_name_from_argument("")).is_empty()
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	assert_int(driver._account_frame).is_equal(-1)
	assert_str(driver._floor_name).is_empty()


func test_show_account_lifts_auto_dismiss_and_holds_the_shipped_paragraph_once() -> void:
	var player := _hub_with_player()
	_arena.run_account.auto_dismiss = true
	var driver := _driver()

	driver._show_account()

	assert_bool(driver._account_shown).is_true()
	assert_bool(_arena.run_account.auto_dismiss).is_false()
	assert_dict(_arena.run_account.account).is_equal(
		{"rotation": RunAccount.SHIPPED_ROTATION, "text": RunAccount.SHIPPED_ACCOUNT}
	)
	_arena.run_account.account = {}
	driver._show_account()
	assert_dict(_arena.run_account.account).override_failure_message("asked twice").is_empty()
	assert_object(player).is_not_null()


## Offline only: a connected run's account is the oracle's to send. And without
## the flag there is nothing to ask.
func test_show_account_is_a_no_op_online_and_without_the_flag() -> void:
	_hub_with_player()
	_arena.run_account.auto_dismiss = true
	var driver := _driver()
	var peer := TestSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return peer
	TestSupport.connect_oracle_link()

	driver._show_account()

	assert_bool(driver._account_shown).is_false()
	assert_bool(_arena.run_account.auto_dismiss).is_true()
	assert_dict(_arena.run_account.account).is_empty()
	TestSupport.reset_oracle_link()

	driver._account_frame = -1
	driver._show_account()
	assert_bool(driver._account_shown).is_false()
	assert_dict(_arena.run_account.account).is_empty()


## R5, the driver's seam: an arena configured as a suppressed boot leaves it —
## auto-dismissing, nothing held — and the ask opens the screen on the next tick.
func test_after_a_suppressed_boot_the_ask_opens_the_screen() -> void:
	var player := _hub_with_player()
	_arena.run_account.auto_dismiss = true
	_arena.run_account._physics_process(0.0)
	assert_dict(_arena.run_state.account_screens).is_empty()
	var driver := _driver()

	driver._show_account()
	_arena.run_account._physics_process(0.0)
	var screen := player.screens.account_screen()
	screen.reconcile()

	assert_bool(screen.is_open()).is_true()


## The body may not exist yet on frame N: the ask is retried each frame until it
## has been made once, so a one-frame window is never lost.
func test_show_account_retries_until_a_body_exists() -> void:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(SEED)
	_arena.build_floor(TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0))
	var driver := _driver()

	driver._show_account()
	assert_bool(driver._account_shown).is_false()
	assert_dict(_arena.run_account.account).is_empty()

	TestSupport.add_player_to_arena(self, _arena, "player:late")
	driver._show_account()
	assert_bool(driver._account_shown).is_true()
	assert_dict(_arena.run_account.account).is_not_empty()


## `--floor-name=` writes the loaded offline document's name only while it has
## none, and never online.
func test_the_floor_name_hook_names_an_unnamed_offline_floor_only() -> void:
	_hub_with_player()
	var driver := _driver()
	driver._floor_name = NAME

	driver._apply_floor_name()
	assert_str(_arena.floor_state.floor_name()).is_equal(NAME)

	_arena.floor_state.floor_doc["name"] = "Already Named"
	driver._apply_floor_name()
	assert_str(_arena.floor_state.floor_name()).is_equal("Already Named")

	_arena.floor_state.floor_doc.erase("name")
	var peer := TestSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return peer
	TestSupport.connect_oracle_link()
	driver._apply_floor_name()
	assert_str(_arena.floor_state.floor_name()).is_empty()
	TestSupport.reset_oracle_link()


## The offline floor zero with one body standing in its hub.
func _hub_with_player() -> PlayerActor:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(SEED)
	_arena.build_floor(TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0))
	var player := TestSupport.add_player_to_arena(self, _arena, "player:capture")
	player.global_position = _arena.floor_state.entry_room_center()
	return player


## A driver in the tree, its own frame schedule switched off (it presses real
## input actions from frame 30), with `--account-frame=12` as if parsed.
func _driver() -> Node:
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	driver.set_process(false)
	driver._account_frame = 12
	return driver
