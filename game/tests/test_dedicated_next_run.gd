extends GdUnitTestSuite

# What a dedicated host does once its party is wiped (#1322): it holds whoever
# joins until the old run's close is acknowledged, then starts one shared run on
# floor zero, and leaves everyone who has not restarted on their Game Over screen.
# The host is a real `--server` bootstrap and the clients are real ENet peers.
# Online cases boot offline and then attach the stub link, so floors load from the
# bundled documents while `run_ended` waits on a real buffer. What a departing
# body settles is `test_wipe_departure.gd`; the client's screen is
# `test_game_over_park.gd`.

const LOG_BOUND_MS := 20000
const SETTLE_FRAMES := 10
## Longer than any case: a death's beat ends when the case says so, not while a
## slow machine is still connecting somebody.
const HELD_BEAT_MS := 3600000
## A level, and a floor, no run here reaches.
const ENDED_LEVEL := 7
## What a replacement run is meant to carry over, or mints fresh by design: the
## launch's own switches, the run's name and epoch, and the restart node itself.
const NOT_COMPARED: Array[String] = [
	"RunState.run_epoch",
	"RunState.replacement_ordinal",
	"RunRestart._state",
	"RunRestart._parked",
	"RunRestart._wait_started_ms",
	"RunRestart._wait_logged_ms",
]

var _net: WipeLoopback
var _host: Arena
var _peer: LinkSupport.StubPeer
var _capture: TestSupport.LogCapture
var _acks := 0


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_acks = 0
	_net = WipeLoopback.new(get_tree())
	_capture = TestSupport.start_log_capture()


func after_test() -> void:
	TestSupport.stop_log_capture(_capture)
	_net.teardown()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.reset_oracle_link()
	TestSupport.assert_input_flag_clear(self)


# --- the next run ------------------------------------------------------------


func test_a_sole_player_who_restarts_lands_alive_on_floor_zero_of_a_new_run() -> void:
	_boot_online()
	await _net.join_with_body(0)
	var old_run := _host.run_state.run_id
	await _wipe()
	_ack()

	await _net.leave(0)
	var peer_id := await _net.join_with_body(0)

	assert_str(_host.run_state.run_id).is_not_equal(old_run)
	assert_bool(_host.run_state.is_active()).is_true()
	assert_int(_host.floor_index).is_equal(0)
	assert_bool(_is_alive(peer_id)).is_true()
	# `join_with_body` returns silently on timeout: the step below needs the body.
	assert_object(_net.body(0)).is_not_null()
	if _net.body(0) != null:
		assert_int(await _turns_for_one_step(0)).is_equal(1)


func test_one_restart_starts_one_run_and_leaves_the_other_player_waiting() -> void:
	_boot_online()
	var waiting := await _two_players()
	await _wipe()
	_ack()
	await _net.pump_until(_is_on_game_over.bind(1))
	assert_bool(_is_on_game_over(1)).is_true()
	var screen := _screen_of(1)
	var old_run := _host.run_state.run_id
	var old_floor := _net.arena(1).floor_state.floor_root
	# The screen reads the run it ended on from this client's own copy.
	_net.arena(1).run_state.level = ENDED_LEVEL

	await _net.leave(0)
	var restarted := await _net.join_with_body(0)
	await _net.pump_until(func() -> bool: return _net.body(1) == null)
	await _pump_frames(SETTLE_FRAMES)

	assert_str(_host.run_state.run_id).is_not_equal(old_run)
	assert_int(_capture.matching("run-restart: begin").size()).is_equal(1)
	assert_bool(_is_alive(restarted)).is_true()
	assert_object(_host.actor_for_peer(waiting)).is_null()
	assert_object(_net.body(1)).is_null()
	assert_object(_net.arena(1).floor_state.floor_root).is_same(old_floor)
	assert_int(_net.arena(1).run_state.level).is_equal(ENDED_LEVEL)
	assert_bool(is_instance_valid(screen) and screen.visible).is_true()


## The new run's floor clears with a player still on Game Over, and nothing the
## waiting client sends is played by its old body.
func test_a_waiting_player_neither_blocks_the_floor_nor_acts_in_the_new_run() -> void:
	_boot_online()
	var waiting := await _two_players()
	var old_actor := _host.actor_for_peer(waiting).actor_id
	await _wipe()
	_ack()
	await _net.leave(0)
	await _net.join_with_body(0)
	var turns := _host.turn_index

	_net.arena(1).turn_controller.request_player_move.rpc_id(1, old_actor)
	var overlay := _mark_mirrors(1)
	_host.floor_overlay.sync_to_all_peers()
	_host.wanderer_roster.sync_to_all_peers()
	var cleared := FloorFixtures.cleanse(_host)
	await _net.pump_until(func() -> bool: return _stairs_text(0) == "STEP HERE TO DESCEND")
	await _pump_frames(SETTLE_FRAMES)
	_assert_mirrors_untouched(1, overlay)

	assert_bool(cleared).is_true()
	assert_int(_host.turn_index).is_equal(turns)
	assert_str(_stairs_text(1)).is_equal("CLEAR FLOOR FIRST")
	assert_str(_stairs_text(0)).is_equal("STEP HERE TO DESCEND")

	_host.floor_loader.load_floor(1)
	await _net.pump_until(func() -> bool: return _net.arena(0).floor_index == 1)
	await _pump_frames(SETTLE_FRAMES)
	assert_int(_net.arena(1).floor_index).is_equal(0)


func test_a_waiting_player_who_restarts_later_joins_the_same_run_late() -> void:
	_boot_online()
	await _two_players()
	await _wipe()
	_ack()
	await _net.leave(0)
	await _net.join_with_body(0)
	var new_run := _host.run_state.run_id
	_host.floor_loader.load_floor(1)

	await _net.leave(1)
	var rejoined := await _net.join_with_body(1)
	await _net.pump_until(func() -> bool: return _net.arena(1).floor_index == 1)
	await _pump_frames(SETTLE_FRAMES)

	assert_int(_capture.matching("run-restart: begin").size()).is_equal(1)
	assert_str(_host.run_state.run_id).is_equal(new_run)
	assert_bool(_is_alive(rejoined)).is_true()
	assert_int(_host.floor_index).is_equal(1)
	assert_int(_net.arena(1).floor_index).is_equal(1)


func test_two_restarts_at_once_share_one_new_run() -> void:
	_boot_online()
	await _two_players()
	await _wipe()
	await _net.leave(0)
	await _net.leave(1)

	_net.dial(0)
	_net.dial(1)
	await _net.connected(0)
	await _net.connected(1)
	_ack()
	await _net.admitted(0)
	await _net.admitted(1)

	assert_int(_capture.matching("run-restart: begin").size()).is_equal(1)
	assert_bool(_is_alive(_net.peer_id(0))).is_true()
	assert_bool(_is_alive(_net.peer_id(1))).is_true()


func test_joiners_during_the_load_wait_for_it_and_start_no_second_run() -> void:
	_boot_online()
	await _net.join_with_body(0)
	_host.floor_loader.load_floor(1)
	await _wipe()
	_ack()
	await _net.leave(0)
	var silent := StalledServer.new()
	_host.floor_loader._oracle_base_url = "http://127.0.0.1:%d" % silent.listen()
	_host._floor_cleared = true
	_host._on_floor_load_failed("the old run's")
	await _net.join(0)
	await _pump_frames(SETTLE_FRAMES)
	var new_run := _host.run_state.run_id
	assert_int(_host.floor_index).is_equal(0)
	assert_bool(_host.is_floor_loaded()).is_false()
	assert_bool(_host.is_floor_cleared()).is_false()
	assert_str(_host.last_floor_error()).is_empty()
	assert_bool((_host.get_node("FloorError") as Label).visible).is_false()

	await _net.join(1)
	await _pump_frames(SETTLE_FRAMES)
	assert_array(_bodies()).is_empty()
	assert_array(_capture.matching("run-restart: load_retry")).is_empty()

	_refuse_floors(false)
	_host.floor_loader.load_floor(0)
	await _net.admitted(0)
	await _net.admitted(1)
	silent.close()

	# `admitted` returns silently on timeout: a joiner held forever fails here.
	assert_bool(_is_alive(_net.peer_id(0))).is_true()
	assert_bool(_is_alive(_net.peer_id(1))).is_true()

	assert_int(_capture.matching("run-restart: begin").size()).is_equal(1)
	assert_str(_host.run_state.run_id).is_equal(new_run)


# --- joining while the party is falling --------------------------------------


func test_a_join_during_the_last_beat_cannot_stop_the_wipe() -> void:
	_boot_online()
	var first := await _net.join_with_body(0)
	var old_run := _host.run_state.run_id
	_die(first)

	var joiner := await _net.join(1)
	var overlay := _mark_mirrors(1)
	_host.sync_floor_to_peer(joiner)
	_host.floor_overlay.sync_to_all_peers()
	_host.wanderer_roster.sync_to_all_peers()
	await _pump_frames(SETTLE_FRAMES)
	assert_object(_host.actor_for_peer(joiner)).is_null()
	assert_object(_net.arena(1).floor_state.floor_root).is_null()
	_assert_mirrors_untouched(1, overlay)
	await TestSupport.finish_death(self, _host)
	assert_bool(_host.run_state.is_active()).is_false()
	_ack()
	await _net.admitted(1)

	assert_str(_host.run_state.run_id).is_not_equal(old_run)
	assert_bool(_is_alive(joiner)).is_true()


func test_a_held_joiner_enters_the_current_run_when_the_wipe_does_not_happen() -> void:
	_boot_online()
	var first := await _net.join_with_body(0)
	var run := _host.run_state.run_id
	_die(first)
	var joiner := await _net.join(1)
	await _pump_frames(SETTLE_FRAMES)
	assert_object(_host.actor_for_peer(joiner)).is_null()

	_host.actor_for_peer(first).is_dead = false
	await _net.admitted(1)

	assert_str(_host.run_state.run_id).is_equal(run)
	assert_bool(_is_alive(joiner)).is_true()
	assert_array(_capture.matching("run-restart: begin")).is_empty()


func test_a_join_beside_a_survivor_enters_the_same_run(
	downed: bool, _test_parameters := [[false], [true]]
) -> void:
	_boot_online()
	var first := await _net.join_with_body(0)
	var run := _host.run_state.run_id
	if downed:
		TestSupport.down_player(self, _host.actor_for_peer(first), TestSupport.ROOMY_CEILING)
	# A floor that fails in an ordinary run is not this node's news.
	_host.floor_loader.floor_load_failed.emit("ordinary")

	var joiner := await _net.join_with_body(1)

	assert_str(_host.run_state.run_id).is_equal(run)
	assert_bool(_is_alive(joiner)).is_true()
	assert_array(_capture.matching("run-restart:")).is_empty()


# --- the old run's close -----------------------------------------------------


func test_nobody_is_admitted_until_the_close_is_acknowledged() -> void:
	_boot_online()
	await _net.join_with_body(0)
	var old_run := _host.run_state.run_id
	await _wipe()
	await _net.leave(0)
	var joiner := await _net.join(0)
	await _pump_frames(SETTLE_FRAMES)
	assert_array(_capture.matching("run-restart: waiting")).is_empty()

	await _pass_log_bound()
	assert_array(_capture.matching("run-restart: waiting")).has_size(1)
	await _pass_log_bound()
	assert_array(_capture.matching("run-restart: waiting")).has_size(2)
	assert_object(_host.actor_for_peer(joiner)).is_null()
	assert_object(_net.arena(0).floor_state.floor_root).is_null()
	assert_str(_host.run_state.run_id).is_equal(old_run)

	_ack()
	await _net.admitted(0)
	await _pump_frames(SETTLE_FRAMES)

	assert_bool(_is_alive(joiner)).is_true()
	assert_array(_capture.matching("run-restart: admit")).has_size(1)
	# The next wait is timed from its own start.
	assert_int(_host.run_restart._wait_started_ms).is_equal(-1)
	assert_int(_host.run_restart._wait_logged_ms).is_equal(-1)


## A close the contract refused was never sent, so no ack can ever cover it: the
## host says so and starts nothing.
func test_a_close_that_was_never_sent_holds_everyone_and_says_so() -> void:
	_boot_online()
	var first := await _net.join_with_body(0)
	var run := _host.run_state.run_id
	_host.run_state.deepest_floor = -1
	_die(first)
	var refused := (
		"run_ended: %s rejected: %s"
		% [
			run,
			str(
				(
					ContractLoader
					. validate(
						ContractLinkChecks.TYPE_RUN_ENDED,
						{
							"run": run,
							"reason": "death",
							"deepest_floor": -1,
							"actors": ["player:%d" % first],
							"epoch": "stand-in",
						}
					)
				)
			)
		]
	)
	await assert_error(func() -> void: _host.game_over.respawn_after_death()).is_push_error(refused)

	await _net.leave(0)
	var joiner := await _net.join(0)
	await _pump_frames(SETTLE_FRAMES)
	await _pass_log_bound()

	(
		assert_bool(OracleLink.buffer().has_pending_of_type([ContractLinkChecks.TYPE_RUN_ENDED]))
		. is_false()
	)
	assert_object(_host.actor_for_peer(joiner)).is_null()
	assert_object(_net.arena(0).floor_state.floor_root).is_null()
	assert_str(_host.run_state.run_id).is_equal(run)
	assert_bool(_host.run_state.is_active()).is_false()
	var said := _capture.matching("run-restart: close_not_enqueued")
	assert_array(said).has_size(2)
	for line: String in said:
		assert_str(line).contains(run).contains("run_ended was never enqueued")
	assert_array(_capture.matching("run-restart: waiting")).is_empty()


func test_a_held_player_who_reconnects_is_still_held_and_still_gets_one_run() -> void:
	_boot_online()
	await _net.join_with_body(0)
	await _wipe()
	await _net.leave(0)
	var first_try := await _net.join(0)
	await _net.leave(0)
	var second_try := await _net.join(0)
	await _pump_frames(SETTLE_FRAMES)
	assert_array(_bodies()).is_empty()
	assert_array(_capture.matching("run-restart: left peer=%d" % first_try)).has_size(1)

	_ack()
	await _net.admitted(0)

	assert_bool(_is_alive(second_try)).is_true()
	assert_array(_capture.matching("run-restart: begin")).has_size(1)


## A wait that outlives one connection keeps its own clock, or a client that
## retries every 20 s would keep the host from ever saying it is waiting.
func test_the_wait_is_timed_across_a_reconnect() -> void:
	_boot_online()
	await _net.join_with_body(0)
	await _wipe()
	await _net.leave(0)
	await _net.join(0)
	await _pump_frames(SETTLE_FRAMES)
	await _net.leave(0)
	await _pump_frames(SETTLE_FRAMES)
	await _net.join(0)

	await _pass_log_bound()

	assert_array(_capture.matching("run-restart: waiting")).has_size(1)


func test_a_dropped_socket_replays_the_close_and_admits_only_on_its_ack() -> void:
	_boot_online()
	await _net.join_with_body(0)
	await _wipe()
	await _net.leave(0)
	await _net.join(0)
	# In place before the drop: the link redials by itself half a second later,
	# which can fall inside any wait here.
	var fresh := LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return fresh
	LinkSupport.drop_link(_peer)
	await _pump_frames(SETTLE_FRAMES)
	assert_array(_bodies()).is_empty()

	OracleLink.poll(OracleLink.BACKOFF_START_S)
	OracleLink.poll(TestSupport.LINK_TICK)
	_peer = fresh
	await _pump_frames(SETTLE_FRAMES)
	assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_RUN_ENDED)).has_size(1)
	assert_array(_bodies()).is_empty()

	_ack()
	await _net.admitted(0)

	assert_array(_bodies()).has_size(1)


func test_a_held_player_who_leaves_for_good_starts_no_run() -> void:
	_boot_online()
	await _net.join_with_body(0)
	var old_run := _host.run_state.run_id
	await _wipe()
	await _net.leave(0)
	await _net.join(0)
	await _net.leave(0)

	_ack()
	await _pump_frames(SETTLE_FRAMES)

	assert_str(_host.run_state.run_id).is_equal(old_run)
	assert_bool(_host.run_state.is_active()).is_false()


func test_with_no_link_the_next_run_needs_no_acknowledgement() -> void:
	_boot([])
	await _net.join_with_body(0)
	var old_epoch := _host.run_state.run_epoch
	await _wipe()

	await _net.leave(0)
	var peer_id := await _net.join_with_body(0)

	assert_str(_host.run_state.run_epoch).is_not_equal(old_epoch)
	assert_bool(_is_alive(peer_id)).is_true()


# --- floor zero --------------------------------------------------------------


func test_a_failed_floor_admits_nobody_and_the_next_join_loads_it_again() -> void:
	_boot_online()
	await _net.join_with_body(0)
	await _wipe()
	_ack()
	await _net.leave(0)
	_refuse_floors(true)
	await _net.join(0)
	await _net.pump_until(_load_has_failed)
	assert_array(_bodies()).is_empty()
	assert_object(_net.arena(0).floor_state.floor_root).is_null()
	assert_array(_capture.matching("run-restart: load_failed")).has_size(1)
	_refuse_floors(false)

	await _net.join_with_body(1)
	await _net.admitted(0)

	assert_array(_capture.matching("run-restart: load_retry")).has_size(1)
	assert_array(_capture.matching("run-restart: begin")).has_size(1)
	assert_array(_bodies()).has_size(2)


# --- identity and state ------------------------------------------------------


func test_a_fixed_seed_survives_every_replacement_under_a_new_run_id() -> void:
	_boot_online(["--seed=77"])
	await _net.join_with_body(0)
	var ids: Array[String] = [_host.run_state.run_id]
	for _again: int in 2:
		await _wipe()
		_ack()
		await _net.leave(0)
		await _net.join_with_body(0)
		assert_int(_host.run_state.run_seed).is_equal(77)
		assert_array(ids).not_contains([_host.run_state.run_id])
		ids.append(_host.run_state.run_id)
	assert_str(ids[1]).is_equal(ids[0] + ":1")
	assert_str(ids[2]).is_equal(ids[0] + ":2")


## The replacement reads exactly as a launch does: every script variable on the
## arena and on its nodes is compared, so a new piece of run state that nobody
## resets fails here rather than leaking into the next party's run.
func test_a_replacement_run_starts_from_the_state_a_launch_does() -> void:
	_boot(["--seed=77"])
	var launched := _state_of(_host)
	var first := await _net.join_with_body(0)
	_spoil_the_run(first)
	await _wipe()
	await _net.leave(0)
	await _net.join(0)
	await _net.pump_until(func() -> bool: return _host.run_state.is_active())
	await _net.leave(0)
	await _pump_frames(SETTLE_FRAMES)

	var replaced := _state_of(_host)
	for key: String in launched:
		(
			assert_str(str(replaced.get(key)))
			. override_failure_message(
				"%s: launch %s, replacement %s" % [key, launched[key], replaced.get(key)]
			)
			. is_equal(launched[key])
		)


## The generated floors follow the new run's own seed, and a refresh the old run
## asked for never lands on the new run's floor of the same number.
func test_the_loader_follows_the_new_run_and_drops_the_old_ones_refresh() -> void:
	_boot([])
	await _net.join_with_body(0)
	var old_seed := _host.run_state.run_seed
	await _wipe()
	await _net.leave(0)
	var silent := StalledServer.new()
	_host.floor_loader._oracle_base_url = "http://127.0.0.1:%d" % silent.listen()
	_host.floor_loader.load_refresh(0)
	await _net.pump_until(func() -> bool: return silent.connection_count() > 0)
	assert_int(_host.floor_loader._pending_refresh_floor).is_equal(0)
	_refuse_floors(false)

	await _net.join_with_body(0)
	silent.close()

	assert_int(_host.run_state.run_seed).is_not_equal(old_seed)
	assert_int(_host.floor_loader._local_seed).is_equal(_host.run_state.run_seed)
	assert_int(_host.floor_loader._pending_refresh_floor).is_equal(-1)


## Each ended run turns the offline record once more: the replacement run reads
## what the one before it wrote.
func test_a_replacement_run_turns_the_local_record_again() -> void:
	var path := create_temp_dir("dedicated_record").path_join("record.json")
	_boot(["--local-record=" + path])
	await _net.join_with_body(0)
	await _wipe()
	assert_int(LocalRecord.open(path).rotation).is_equal(1)

	await _net.leave(0)
	await _net.join_with_body(0)
	await _wipe()

	assert_int(LocalRecord.open(path).rotation).is_equal(2)


## With everyone gone nothing blocks the ended run's floor from clearing after its
## end already forgot which floors were cleansed.
func test_a_floor_cleansed_after_the_end_is_hostile_again_in_the_next_run() -> void:
	_boot([])
	await _net.join_with_body(0)
	await _wipe()
	await _net.leave(0)
	await _pump_frames(SETTLE_FRAMES)
	FloorFixtures.cleanse(_host)
	assert_bool(_host.floor_state.is_floor_cleansed(0)).is_true()

	await _net.join_with_body(0)

	assert_bool(_host.floor_state.is_floor_cleansed(0)).is_false()
	assert_bool(_host.evaluate_floor_clear()).is_false()


## The last one down is often the one that just disconnected: the end is told only
## to peers that are still there.
func test_a_run_ends_without_calling_a_peer_that_is_gone() -> void:
	_boot([])
	var gone := 4242
	_host.floor_spawner.spawn_player(gone)
	_die(gone)

	await assert_error(func() -> void: _host.game_over.respawn_after_death()).is_success()

	assert_bool(_host.run_state.is_active()).is_false()


## A body outlives its peer until the end of the frame it left in, and the next run
## can begin in that frame: such a player is not parked, nor called.
func test_the_next_run_parks_no_player_who_is_gone() -> void:
	_boot([])
	var gone := 4242
	_host.floor_spawner.spawn_player(gone)
	await _wipe()

	await _net.join_with_body(0)

	assert_array(_capture.matching("run-restart: begin")).has_size(1)
	assert_object(_host.actor_for_peer(gone)).is_null()
	assert_bool(_host.run_restart.is_withheld(gone)).is_false()


func test_a_returned_run_stays_returned_and_the_next_join_starts_another() -> void:
	_boot_online()
	var first := await _net.join_with_body(0)
	var old_run := _host.run_state.run_id
	_host.game_over.end_game(_host.actor_for_peer(first), GameOverFlow.GAME_OVER_RETURNED)
	OracleLink.poll(TestSupport.LINK_TICK)
	_ack()

	await _net.leave(0)
	await _net.join_with_body(0)

	var ends := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_RUN_ENDED)
	assert_array(ends).has_size(1)
	assert_str(str(ends[0]["payload"]["reason"])).is_equal("returned")
	assert_str(_host.run_state.run_id).is_not_equal(old_run)


# --- a listen server is left alone -------------------------------------------


func test_a_listen_server_holds_nobody_and_replaces_nothing() -> void:
	_host = _net.boot(self, PackedStringArray(["--skip-intro"]))
	await _net.join_with_body(0)
	var epoch := _host.run_state.run_epoch
	await _wipe()

	var joiner := await _net.join_with_body(1)
	await _pump_frames(SETTLE_FRAMES)

	assert_object(_host.actor_for_peer(joiner)).is_not_null()
	assert_str(_host.run_state.run_epoch).is_equal(epoch)
	assert_bool(_host.run_state.is_active()).is_false()
	assert_array(_capture.matching("run-restart:")).is_empty()
	var client_restart := _net.arena(0).get_node_or_null("RunRestart")
	assert_bool(client_restart != null and client_restart.get("_host_holds")).is_false()


## A bot's launch plays one run and quits; its body has no peer to leave with.
func test_a_dedicated_bot_run_is_never_replaced() -> void:
	_boot(["--bot=dodge"])

	assert_bool(_host.run_restart.is_processing()).is_false()


# --- helpers -----------------------------------------------------------------


func _boot(extra: Array) -> void:
	var args := PackedStringArray(["--server", "--skip-intro"])
	args.append_array(PackedStringArray(extra))
	_host = _net.boot(self, args)


func _boot_online(extra: Array = []) -> void:
	_boot(extra)
	_peer = LinkSupport.StubPeer.new()
	LinkSupport.connect_oracle_link(_peer)
	_host.run_state.run_id = OracleLink.name_run(_host.run_state.run_seed)


## Both clients playing. Returns the second one's peer id.
func _two_players() -> int:
	await _net.join_with_body(0)
	return await _net.join_with_body(1)


func _die(peer_id: int) -> void:
	var body := _host.actor_for_peer(peer_id)
	TestSupport.down_player(self, body, TestSupport.ROOMY_CEILING)
	_host.game_over._let_go(body, PackedStringArray(), false)
	_host.game_over.death_deadline_ms = Time.get_ticks_msec() + HELD_BEAT_MS


## Every player falls and the beat runs out.
func _wipe() -> void:
	for body: PlayerActor in _bodies():
		_die(body.owner_peer_id)
	await TestSupport.finish_death(self, _host)
	assert_bool(_host.run_state.is_active()).is_false()


## The oracle's ack for everything written so far.
func _ack() -> void:
	OracleLink.poll(TestSupport.LINK_TICK)
	_acks += 1
	LinkSupport.deliver_frame(
		_peer, LinkSupport.make_ack_frame(_acks, OracleLink.buffer().last_seq())
	)


func _bodies() -> Array:
	return _host.actors.get_children().filter(
		func(child: Node) -> bool:
			return child is PlayerActor and not child.is_queued_for_deletion()
	)


func _is_alive(peer_id: int) -> bool:
	var body := _host.actor_for_peer(peer_id)
	return (
		_host.run_state.is_active() and body != null and not body.is_dead and not body.is_game_over
	)


func _screen_of(client: int) -> GameOverScreen:
	var body := _net.body(client)
	return null if body == null else body.screens.game_over_screen()


## Whether client `client` sees its own Game Over and has heard that the host leaves
## it to them. The screen opens off an unreliable stream that ENet thins when round
## trips slow down, so a case waits for this rather than for a number of frames.
func _is_on_game_over(client: int) -> bool:
	var screen := _screen_of(client)
	return screen != null and screen.visible and _net.arena(client).run_restart._host_holds


## Puts values no host sends into client `client`'s copies of the overlay and the
## roster, and returns the overlay as marked.
func _mark_mirrors(client: int) -> Dictionary:
	_net.arena(client).floor_overlay._baseline = {"ember": 0.75}
	_net.arena(client).wanderer_roster._mirror_cleansed = [ENDED_LEVEL]
	return _net.arena(client).floor_overlay.snapshot()


func _assert_mirrors_untouched(client: int, overlay: Dictionary) -> void:
	assert_dict(_net.arena(client).floor_overlay.snapshot()).is_equal(overlay)
	assert_array(_net.arena(client).wanderer_roster._mirror_cleansed).is_equal([ENDED_LEVEL])


## What client `client`'s stairs say, or "" while the floor is still on its way.
func _stairs_text(client: int) -> String:
	var root := _net.arena(client).floor_state.floor_root
	if root == null:
		return ""
	var stairs := root.get_node("Stairs")
	return (stairs.get_node(FloorTrigger.SUBTITLE_NAME) as Label).text


func _pump_frames(count: int) -> void:
	for _frame: int in count:
		await TestSupport.advance_one_physics_frame(self)


## The turns the host credits client `client`'s own body with for one board step,
## sent as the game sends it: the position travels inside the request, so the step
## and its request cannot reach the host apart and be billed as two.
func _turns_for_one_step(client: int) -> int:
	var body := _host.actor_for_peer(_net.peer_id(client))
	await _pump_frames(SETTLE_FRAMES)
	var before := body.turns_taken
	_net.body(client).position += NetLoopback.STEP
	_net.arena(client).turn_controller.player_move_resolved(_net.body(client))
	await _net.pump_until(func() -> bool: return body.turns_taken > before)
	await _pump_frames(SETTLE_FRAMES)
	return body.turns_taken - before


## Back-dates the host's last wait line past its bound, then lets it look.
func _pass_log_bound() -> void:
	var restart := _host.get_node_or_null("RunRestart")
	assert_object(restart).is_not_null()
	if restart != null:
		restart.set("_wait_logged_ms", int(restart.get("_wait_logged_ms")) - LOG_BOUND_MS)
	await _pump_frames(2)


## Sends the loader to an oracle nothing is listening for, or back to the bundled
## floors.
func _refuse_floors(refused: bool) -> void:
	_host.floor_loader._oracle_base_url = "http://127.0.0.1:1" if refused else ""


## Whether the loader has run out of attempts, with its pause between them skipped.
func _load_has_failed() -> bool:
	_host.floor_loader._process(FloorLoader.ORACLE_LOAD_RETRY_DELAY_S)
	return not _host.last_floor_error().is_empty()


## Marks on the ending run what a launch does not have.
func _spoil_the_run(peer_id: int) -> void:
	_host.floor_loader.load_floor(1)
	_host.turn_controller.current_tick = 40
	_host.turn_index = 9
	_host.floor_state.record_checkpoint(1, "room:0")
	_host.floor_state._cleansed_floors[0] = true
	_host.floor_state.record_dead_spawn(0, "enemy:gone")
	_host.floor_transitions.queue_respawn(3, "3:room:0", _host.actor_for_peer(peer_id))
	_host.run_state.add_experience(500)
	_host.run_state.scars = 2
	_host.corpse_ledger.drop_body("player:old", 5, 1, Vector2.ZERO, null)


## `Node.variable -> text` for every script variable the arena and its nodes hold
## that is not an engine object. Objects are the scene's own wiring; those the run
## replaces (bodies, floor geometry) are asserted on where they matter.
func _state_of(arena: Arena) -> Dictionary:
	var found := {}
	var nodes: Array[Node] = [arena]
	nodes.append_array(arena.get_children())
	for node: Node in nodes:
		if node.get_script() == null or not _is_scene_node(node, arena):
			continue
		for property: Dictionary in node.get_property_list():
			if not int(property["usage"]) & PROPERTY_USAGE_SCRIPT_VARIABLE:
				continue
			var key := "%s.%s" % [node.name, property["name"]]
			var value: Variant = node.get(property["name"])
			if value is Object or value is Callable or key in NOT_COMPARED:
				continue
			if var_to_str(value).contains("Object("):
				continue
			found[key] = var_to_str(value)
	return found


func _is_scene_node(node: Node, arena: Arena) -> bool:
	return node == arena or node.owner == arena
