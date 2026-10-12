extends GdUnitTestSuite

## How a launch wires the account from above (RFC 0010 B2, #535). A launch with a
## player at the keys and no oracle holds the shipped paragraph at boot; a
## connected one holds whatever the hello brings. A launch with nobody at the keys
## — a tool main's scripted capture (`suppress_intro`), `--skip-intro`, or any bot
## that does not answer the screen — auto-dismisses for its own bodies and holds
## nothing at all (R5), so a capture driver's explicit ask is the first offer. The
## full-run bot and strongarm are shown the screen and answer it.
##
## Every boot here is freed before the loopback, for
## `test_game_bootstrap_listen.gd`'s reason, and none ticks a body in the hub with
## an unanswered screen: only plain and suppressed launches are booted.

const PLAY_DRIVER_SCRIPT := preload("res://tools/play/play_driver.gd")
## A local port nothing listens on (`test_floor_loader.gd`'s trick).
const UNREACHABLE_ORACLE := "http://127.0.0.1:1"

var _net: TestSupport.NetLoopback
var _bootstrap: GameBootstrap


func before_test() -> void:
	EventSink.clear()
	GameBootstrap.suppress_intro = false
	_net = TestSupport.NetLoopback.new(get_tree())


func after_test() -> void:
	if is_instance_valid(_bootstrap):
		_bootstrap.free()
	_bootstrap = null
	_net.teardown()
	TestSupport.reset_oracle_link()
	GameBootstrap.suppress_intro = false
	EventSink.clear()
	await get_tree().process_frame
	await get_tree().process_frame
	TestSupport.assert_input_flag_clear(self)


func test_auto_dismissal_is_for_launches_with_nobody_at_the_keys() -> void:
	var cases := [
		[PackedStringArray([]), false, false],
		[PackedStringArray([]), true, true],
		[PackedStringArray(["--skip-intro"]), false, true],
		[PackedStringArray(["--bot=dodge"]), false, true],
		[PackedStringArray(["--bot=someday"]), false, true],
		[PackedStringArray(["--bot=full-run"]), false, false],
		[PackedStringArray(["--bot=strongarm"]), false, false],
	]
	for entry: Array in cases:
		var parsed := GameBootstrap.parse_launch_mode(entry[0])
		(
			assert_bool(GameBootstrap.account_auto_dismissed(parsed, bool(entry[1])))
			. override_failure_message("%s, suppressed=%s" % [str(entry[0]), str(entry[1])])
			. is_equal(bool(entry[2]))
		)


func test_a_plain_offline_launch_holds_the_shipped_paragraph() -> void:
	_bootstrap = TestSupport.boot_game(self, _net.server_root)

	var account := _bootstrap.arena.run_account
	assert_bool(account.auto_dismiss).is_false()
	assert_dict(account.account).is_equal(
		{"rotation": RunAccount.SHIPPED_ROTATION, "text": RunAccount.SHIPPED_ACCOUNT}
	)


## R5: nothing to show, so nothing is held.
func test_an_auto_dismissed_launch_holds_nothing() -> void:
	var cases := [
		[PackedStringArray([]), true],
		[PackedStringArray(["--skip-intro"]), false],
		[PackedStringArray(["--bot=dodge"]), false],
	]
	for entry: Array in cases:
		GameBootstrap.suppress_intro = bool(entry[1])
		var bootstrap := TestSupport.boot_game(self, _net.server_root, 0, entry[0])
		var account := bootstrap.arena.run_account
		var label := "%s, suppressed=%s" % [str(entry[0]), str(entry[1])]
		assert_bool(account.auto_dismiss).override_failure_message(label).is_true()
		assert_dict(account.account).override_failure_message(label).is_empty()
		bootstrap.free()
		GameBootstrap.suppress_intro = false


## R5, through a real boot: the capture driver's ask is the first offer, so the
## booted body's screen opens on it.
func test_a_suppressed_boot_then_the_drivers_ask_opens_the_screen() -> void:
	GameBootstrap.suppress_intro = true
	_bootstrap = TestSupport.boot_game(self, _net.server_root)
	assert_bool(_bootstrap.arena.run_account.auto_dismiss).is_true()
	assert_dict(_bootstrap.arena.run_account.account).is_empty()
	var driver: Node = auto_free(PLAY_DRIVER_SCRIPT.new())
	add_child(driver)
	# Its own schedule presses real input actions from frame 30; only the hook runs.
	driver.set_process(false)
	driver._account_frame = 12

	driver._show_account()
	var body := _bootstrap.arena.actor_for_peer(1)
	assert_object(body).is_not_null()
	if body == null:
		return
	var screen := body.screens.account_screen()
	await _net.pump_until(func() -> bool: return screen.is_open())

	assert_bool(screen.is_open()).is_true()
	assert_str(_bootstrap.arena.run_account.state_for(body)).is_equal(RunAccount.OPEN)
	assert_bool(driver._account_shown).is_true()


## A connected launch holds nothing until a hello brings an account, then holds
## exactly the one delivered.
func test_an_oracle_launch_holds_the_account_its_hello_brings() -> void:
	var peer := TestSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return peer
	_bootstrap = TestSupport.boot_game(
		self, _net.server_root, 0, PackedStringArray(["--oracle=%s" % UNREACHABLE_ORACLE])
	)
	var account := _bootstrap.arena.run_account
	assert_bool(OracleLink.is_active()).is_true()
	assert_dict(account.account).is_empty()
	OracleLink.poll(TestSupport.LINK_TICK)
	var delivered := {"rotation": 2, "text": "The stair went on without them."}

	peer.deliver(TestSupport.make_hello_frame(1, [], delivered))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_dict(account.account).is_equal(delivered)


## A remote client's flag is its own, set before its early return; it never holds
## the shipped paragraph, which is the authority's to offer.
func test_a_remote_client_sets_its_own_flag_and_holds_nothing() -> void:
	for entry: Array in [
		[PackedStringArray([]), false], [PackedStringArray(["--skip-intro"]), true]
	]:
		var args := PackedStringArray(["--connect=127.0.0.1:1"])
		args.append_array(entry[0])
		var bootstrap := GameBootstrap.new()
		bootstrap.use_launch_args(args)
		_net.client_root.add_child(bootstrap)
		bootstrap.set_process(false)

		assert_bool(bootstrap.arena.run_account.auto_dismiss).is_equal(bool(entry[1]))
		assert_dict(bootstrap.arena.run_account.account).is_empty()
		bootstrap.free()


## The capture's two new flags pass through the launch parser untouched:
## `--floor-name=` is not `--floor=`.
func test_the_capture_flags_do_not_reach_the_launch_parser() -> void:
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray(["--floor-name=The Lantern Stair", "--account-frame=12"])
	)

	assert_int(int(parsed["floor"])).is_equal(0)
	assert_str(String(parsed["bot"])).is_empty()
