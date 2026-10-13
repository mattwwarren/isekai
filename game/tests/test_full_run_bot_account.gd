extends GdUnitTestSuite

## The account screen through the bot (RFC 0010 B2, #535): `FullRunBot` starts in
## the hub of the offline floor zero, is offered the shipped paragraph, sees the
## real screen open and dismisses it through `choose` as a player would, then
## plays on. Its dismissal is `AccountScreen.bot_dismiss`, a static on the screen
## so the bot file stays under its line ceiling; the decision table is pinned here
## row by row (R9). An open level-up keeps its priority over an owed account.
##
## `quit_on_finish` is false so `FullRunBot._finish()` ends this test rather than
## the process — `test_full_run_bot_ascend.gd`'s reason. The budget is in physics
## ticks (#307).

const _MAX_PHYSICS_TICKS := 600
const _WORLD := "world-1"
const _LOCAL_SEED := 1

var _arena: Arena
var _player: PlayerActor
var _bot: FullRunBot


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(1)
	_arena.floor_loader.configure("", _WORLD, "", _LOCAL_SEED)
	_arena.floor_loader.load_floor(FloorTransitions.HUB_FLOOR)
	assert_int(_arena.floor_index).is_equal(FloorTransitions.HUB_FLOOR)
	_player = TestSupport.add_player_to_arena(self, _arena, "player:account-bot")
	_player.global_position = _arena.floor_state.entry_room_center()
	assert_bool(_arena.floor_transitions.is_in_the_hub(_player)).is_true()


## The screen rebuilds its children in place; the old ones are freed on an idle
## frame, as `test_taunt_card.gd` spends two for.
func after_test() -> void:
	for action in FullRunBot.MOVE_ACTIONS:
		Input.action_release(action)
	await get_tree().process_frame
	await get_tree().process_frame
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_the_bot_is_shown_the_account_dismisses_it_and_plays_on() -> void:
	_add_bot()
	_arena.run_account.hold_shipped()

	var run := await _run_until_seen()

	assert_bool(run["seen"]).override_failure_message("never shown the screen").is_true()
	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.SEEN)
	assert_int(RunAccount.seen_rotation(_player.actor_id)).is_equal(RunAccount.SHIPPED_ROTATION)
	await _assert_plays_on()


## A launch with nobody at the keys never shows the screen: the authority marks
## the bot's own body seen at the offer, and the bot walks straight on.
func test_an_auto_dismissed_body_is_never_shown_the_screen_and_plays_on() -> void:
	_arena.run_account.auto_dismiss = true
	_add_bot()
	_arena.run_account.hold_shipped()

	var run := await _run_until_seen()

	assert_bool(run["seen"]).override_failure_message("shown the screen").is_false()
	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.SEEN)
	await _assert_plays_on()


## Last in the bot's chain: an open level-up is answered first, and the account
## waits behind it, so the owed paragraph never starves it.
func test_an_open_level_up_is_answered_before_an_owed_account() -> void:
	var level_up := TestSupport.open_level_up(_arena, _player)
	assert_bool(level_up != null and level_up.is_open()).is_true()
	_add_bot()
	_arena.run_account.hold_shipped()
	var order: Array = []

	for _tick: int in _MAX_PHYSICS_TICKS:
		await TestSupport.advance_one_physics_frame(self)
		if _arena.run_level_up.pending_for(_player.actor_id) == 0 and not order.has("level-up"):
			order.append("level-up")
		if _arena.run_account.state_for(_player) == RunAccount.SEEN:
			order.append("account")
			break

	assert_array(order).is_equal(["level-up", "account"])


func test_bot_dismiss_with_no_entry_or_a_seen_one_does_nothing() -> void:
	assert_bool(AccountScreen.bot_dismiss(_arena, _player)).is_false()

	_offer()
	assert_bool(_arena.run_account.dismiss(_player)).is_true()

	assert_bool(AccountScreen.bot_dismiss(_arena, _player)).is_false()
	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.SEEN)


func test_bot_dismiss_through_an_open_screen_chooses_it() -> void:
	_offer()
	var screen := _player.screens.account_screen()
	screen.reconcile()
	assert_bool(screen.is_open()).is_true()

	assert_bool(AccountScreen.bot_dismiss(_arena, _player)).is_true()

	assert_bool(screen.is_open()).is_false()
	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.SEEN)


## A body with no screen of its own (a headless one, here its layer freed) is
## dismissed on the authority directly.
func test_bot_dismiss_with_no_screen_dismisses_on_the_authority() -> void:
	_offer()
	_player.get_node("AccountLayer").free()
	assert_object(_player.screens.account_screen()).is_null()

	assert_bool(AccountScreen.bot_dismiss(_arena, _player)).is_true()

	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.SEEN)


## Held — behind a level-up, a loading floor, the taunt card — is not handled, so
## whatever holds it keeps its priority, and the entry stays open.
func test_bot_dismiss_while_the_screen_is_held_does_nothing() -> void:
	_offer()
	var screen := _player.screens.account_screen()
	var holds := [
		[
			func() -> void: TestSupport.open_level_up(_arena, _player),
			func() -> void: _player._level_up_screen().close(),
		],
		[func() -> void: _arena._floor_loaded = false, func() -> void: _arena._floor_loaded = true],
		[
			func() -> void:
				_arena.run_taunt.show_taunt_for(_player.actor_id, "Ossery", "Down here."),
			func() -> void: _player._taunt_card().skip(),
		],
	]
	for hold: Array in holds:
		(hold[0] as Callable).call()
		screen.reconcile()
		assert_bool(screen.is_open()).is_false()

		assert_bool(AccountScreen.bot_dismiss(_arena, _player)).is_false()

		assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.OPEN)
		(hold[1] as Callable).call()


func _add_bot() -> void:
	_bot = auto_free(FullRunBot.new())
	_bot.actor = _player
	_bot.seed_value = 1
	_bot.floors_to_clear = 1
	_bot.quit_on_finish = false
	add_child(_bot)


func _offer() -> void:
	_arena.run_account.hold_shipped()
	assert_bool(_arena.run_account._offer_to(_player)).is_true()


## Ticks until the body's entry is `SEEN` or the budget runs out. `seen` is
## whether the screen was ever open — watched on its own visibility edge, since
## it may open and be answered inside one frame.
func _run_until_seen() -> Dictionary:
	var screen := _player.screens.account_screen()
	assert_object(screen).is_not_null()
	var run := {"seen": false}
	var watch := func() -> void: run["seen"] = run["seen"] or screen.visible
	screen.visibility_changed.connect(watch)
	for _tick: int in _MAX_PHYSICS_TICKS:
		await TestSupport.advance_one_physics_frame(self)
		if _arena.run_account.state_for(_player) == RunAccount.SEEN:
			break
	screen.visibility_changed.disconnect(watch)
	return run


## After the dismissal the bot keeps playing: it clears floor zero and takes its
## stairs down, finishing the one floor it was asked for, as it would with no
## account at all.
func _assert_plays_on() -> void:
	for _tick: int in _MAX_PHYSICS_TICKS:
		if _bot._finished:
			break
		await TestSupport.advance_one_physics_frame(self)
	(
		assert_bool(_bot._finished)
		. override_failure_message("the bot never finished (floor %d)" % _arena.floor_index)
		. is_true()
	)
	assert_str(String(_bot.last_result.get("status", ""))).is_equal("passed")
	assert_str(String(_bot.last_result.get("reason", ""))).is_equal("floors-cleared")
	assert_int(_arena.floor_index).is_equal(FloorTransitions.HUB_FLOOR + 1)
