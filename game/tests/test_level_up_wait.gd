extends GdUnitTestSuite

## `--level-up-wait-s=<seconds>` (#664): how long a level-up menu listens for the
## oracle, and how long an unanswered request holds the actor's offer slot, are
## the host's to set at launch. The default is today's 60 s / 360 s; a longer
## wait carries a TTL of wait + `OFFER_TTL_MARGIN_MS`, so an offer is never
## abandoned before its own listening leg ends.
##
## Every case drives `OracleLink` through the peer-factory seam against
## `LinkSupport.StubPeer`; none reaches a model (D-LLM). The listening and TTL
## legs are wall-clock round-trip bounds (D-AUTH), so the cases back-date the
## stamps `RunLevelUp` writes rather than sleeping.

const TICK := 1.0 / 60.0

var _arena: Arena
var _peer: LinkSupport.StubPeer
var _net: NetLoopback = null
var _bootstrap: GameBootstrap = null


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(12345)


func after_test() -> void:
	# See `test_level_up_offers.gd`: `LevelUpScreen._rebuild()` leaves detached
	# subtrees until the free queue flushes.
	await get_tree().process_frame
	# Freed before `_net.teardown()`: the booted game spawned a replicated body.
	if is_instance_valid(_bootstrap):
		_bootstrap.free()
	_bootstrap = null
	if _net != null:
		_net.teardown()
		_net = null
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_without_configuration_the_wait_and_ttl_are_todays_constants() -> void:
	var run_level_up := _arena.run_level_up

	assert_int(run_level_up._listening_deadline_ms).is_equal(60_000)
	assert_int(run_level_up._offer_ttl_ms).is_equal(360_000)
	(
		assert_int(RunLevelUp.OFFER_TTL_MS)
		. override_failure_message("the default TTL is the default wait plus the margin")
		. is_equal(RunLevelUp.LISTENING_DEADLINE_MS + RunLevelUp.OFFER_TTL_MARGIN_MS)
	)
	assert_int(RunLevelUp.OFFER_TTL_MS).is_equal(360_000)


func test_the_wait_is_clamped_and_the_ttl_is_always_the_wait_plus_the_margin() -> void:
	var cases := [
		[5, 30_000, 330_000],
		[-1, 30_000, 330_000],
		[60, 60_000, 360_000],
		[300, 300_000, 600_000],
		[600, 600_000, 900_000],
		[100000, 600_000, 900_000],
	]
	for entry: Array in cases:
		var run_level_up := _fresh_run_level_up()
		run_level_up.configure_listening_wait(int(entry[0]))
		(
			assert_int(run_level_up._listening_deadline_ms)
			. override_failure_message("wait for %d s" % int(entry[0]))
			. is_equal(int(entry[1]))
		)
		(
			assert_int(run_level_up._offer_ttl_ms)
			. override_failure_message("ttl for %d s" % int(entry[0]))
			. is_equal(int(entry[2]))
		)


func test_a_configured_wait_sets_how_long_a_menu_listens() -> void:
	LinkSupport.connect_oracle_link()
	_arena.run_level_up.configure_listening_wait(300)
	var player := TestSupport.add_player_to_arena(self, _arena, "player:long_wait")

	var before := Time.get_ticks_msec()
	var screen := TestSupport.open_level_up_on_link(self, _arena, player)
	var after := Time.get_ticks_msec()

	var state: Dictionary = _arena.run_level_up._offer_state[player.actor_id]
	var listening_until := int(state["listening_until_ms"])
	assert_int(listening_until).is_greater_equal(before + 300_000)
	assert_int(listening_until).is_less_equal(after + 300_000)
	assert_int(screen._mode).is_equal(LevelUpScreen.Mode.LISTENING)


func test_an_offer_outlives_the_default_ttl_when_the_wait_is_longer() -> void:
	LinkSupport.connect_oracle_link()
	_arena.run_level_up.configure_listening_wait(300)
	var player := TestSupport.add_player_to_arena(self, _arena, "player:long_ttl")
	var screen := TestSupport.open_level_up_on_link(self, _arena, player)
	assert_str(TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)).is_not_empty()

	# 400 s is past the 300 s wait and past the old 360 s TTL, so the offer
	# survives here only because the TTL follows the configured wait.
	TestSupport.back_date_listening(_arena, player.actor_id)
	var state: Dictionary = _arena.run_level_up._offer_state[player.actor_id]
	state["requested_at_ms"] = Time.get_ticks_msec() - 400_000
	await TestSupport.advance_one_physics_frame(self)

	assert_int(screen._mode).is_equal(LevelUpScreen.Mode.CANNED)
	(
		assert_str(TestSupport.live_offer_id(_arena.run_level_up, player.actor_id))
		. override_failure_message("A4: the slot stays live past the listening leg and the old TTL")
		. is_not_empty()
	)

	state["requested_at_ms"] = Time.get_ticks_msec() - 600_001
	await TestSupport.advance_one_physics_frame(self)

	(
		assert_str(TestSupport.live_offer_id(_arena.run_level_up, player.actor_id))
		. override_failure_message("abandoned once wait + margin has passed")
		. is_empty()
	)


## #672: the wait bounds the model only; an owed pick has no clock of its own.
func test_the_pick_never_expires_whatever_the_wait() -> void:
	_arena.run_level_up.configure_listening_wait(300)
	var player := TestSupport.add_player_to_arena(self, _arena, "player:no_clock")
	var screen := TestSupport.open_level_up(_arena, player)

	for _frame: int in 5 * TurnIdleBound.physics_frames(RunLevelUp.LISTENING_DEADLINE_MS):
		LevelUpPickHolds._poll_pick_holds(_arena.run_level_up)

	assert_int(_arena.run_level_up.pending_for(player.actor_id)).is_equal(1)
	assert_bool(screen.is_open()).is_true()


func test_a_launch_flag_reaches_the_authority_run_level_up() -> void:
	_net = NetLoopback.new(get_tree())

	_bootstrap = TestSupport.boot_game(
		self, _net.server_root, 0, PackedStringArray(["--level-up-wait-s=300"])
	)

	assert_int(_bootstrap.arena.run_level_up._listening_deadline_ms).is_equal(300_000)
	assert_int(_bootstrap.arena.run_level_up._offer_ttl_ms).is_equal(600_000)


func test_a_launch_without_the_flag_keeps_the_defaults() -> void:
	_net = NetLoopback.new(get_tree())

	_bootstrap = TestSupport.boot_game(self, _net.server_root, 0)

	assert_int(_bootstrap.arena.run_level_up._listening_deadline_ms).is_equal(60_000)
	assert_int(_bootstrap.arena.run_level_up._offer_ttl_ms).is_equal(360_000)


## A `RunLevelUp` no earlier table row has touched, so each row starts from the
## constructor defaults.
func _fresh_run_level_up() -> RunLevelUp:
	var run_level_up: RunLevelUp = auto_free(RunLevelUp.new())
	return run_level_up
