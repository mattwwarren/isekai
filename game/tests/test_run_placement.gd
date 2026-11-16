extends GdUnitTestSuite

## The authority's side of placing an attribute point (RFC 0017 B2, #1067): the
## refusal reasons, the `placement` frame, the ledger moving only by observed growth
## of the oracle's layer, the wall-clock bounds and the settling hold, a reborn or
## departing body, and the remote request. Set-up follows `test_run_armed.gd`: an
## arena, a body and a stub-peer link. The clock is a test-owned integer behind
## `RunPlacement._now_ms`, so no case sleeps. `_open_net` and `_rpc_barrier` mirror
## `test_run_armed.gd`'s.

const ACTOR := "player:placer"
const SEED := 20261115
const FAR := Vector2(9000.0, 0.0)

var _arena: Arena
var _player: PlayerActor
var _peer: LinkSupport.StubPeer
var _log: TestSupport.LogCapture
var _clock_ms := 1000
var _sync_count := 0
var _stages: Array = []
var _net: NetLoopback = null
var _client_body: PlayerActor = null
var _guest: PlayerActor = null
var _client_stages: Array = []


func before_test() -> void:
	SkillLedger.clear()
	EventSink.clear()
	_clock_ms = 1000
	_sync_count = 0
	_stages = []
	_client_stages = []
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(SEED)
	_player = TestSupport.add_player_to_arena(self, _arena, ACTOR)
	_log = TestSupport.start_log_capture()


func after_test() -> void:
	TestSupport.stop_log_capture(_log)
	if _net != null:
		_net.teardown()
	_net = null
	await get_tree().process_frame
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_oracle_link_idle(self)
	TestSupport.assert_input_flag_clear(self)


## Points awarded, the zero baseline stored, the link up, and the seams swapped for
## the test-owned clock and a sync counter.
func _ready_body(level_ups := 1, layer := {}) -> void:
	LedgerSupport.award_and_store_baseline(_arena, ACTOR, level_ups, layer)
	LinkSupport.connect_oracle_link()
	_seam(_arena)
	_arena.run_placement.stage_reached.connect(
		func(actor_id: String, stage: String, reason: String) -> void:
			_stages.append([actor_id, stage, reason])
	)


func _seam(arena: Arena) -> void:
	arena.run_placement._now_ms = func() -> int: return _clock_ms
	arena.run_placement._sync = func(_body: PlayerActor) -> void: _sync_count += 1


func _placements() -> Array:
	OracleLink.poll(TestSupport.LINK_TICK)
	return LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_PLACEMENT)


func _unspent() -> int:
	return AttributePoints.unspent_for(_arena.run_state.attribute_points, ACTOR)


func _layer(attribute: String) -> int:
	return PlacedLayer.value_for(_arena.run_state.placed_layers, ACTOR, attribute)


func _stage_names() -> Array:
	return _stages.map(func(entry: Array) -> String: return entry[1])


## One poll of the bounds at `at_ms`.
func _poll(at_ms: int) -> void:
	_clock_ms = at_ms
	_arena.run_placement._physics_process(0.0)


func _refused(reason: String, attribute := "str") -> void:
	assert_str(_arena.run_placement.apply(_player, attribute)).is_equal(reason)
	assert_array(_placements()).is_empty()


# --- refusals -----------------------------------------------------------------


func test_a_placement_during_a_fight_is_refused_and_accepted_once_it_ends() -> void:
	_ready_body()
	var enemy := LinkSupport.start_hostile_fight(self, _arena, _player)
	await TestSupport.advance_one_physics_frame(self)

	_refused(RunPlacement.REASON_IN_FIGHT)

	LinkSupport.end_hostile_fight(enemy)
	await TestSupport.advance_one_physics_frame(self)
	assert_str(_arena.run_placement.apply(_player, "str")).is_empty()


func test_a_dead_downed_or_game_over_body_is_refused_as_unavailable() -> void:
	_ready_body()
	_player.is_dead = true
	_refused(RunPlacement.REASON_UNAVAILABLE)
	_player.is_dead = false
	_player.is_downed = true
	_refused(RunPlacement.REASON_UNAVAILABLE)
	_player.is_downed = false
	_player.is_game_over = true
	_refused(RunPlacement.REASON_UNAVAILABLE)


func test_an_inactive_run_and_a_null_body_are_refused_as_unavailable() -> void:
	_ready_body()
	_arena.run_state.active = false
	_refused(RunPlacement.REASON_UNAVAILABLE)
	_arena.run_state.active = true
	assert_str(_arena.run_placement.apply(null, "str")).is_equal(RunPlacement.REASON_UNAVAILABLE)


func test_a_non_authority_arena_refuses_to_apply() -> void:
	_ready_body()
	_arena.set_multiplayer_authority(2)

	_refused(RunPlacement.REASON_UNAVAILABLE)

	_arena.set_multiplayer_authority(1)


func test_with_no_link_the_refusal_is_no_link() -> void:
	LedgerSupport.award_and_store_baseline(_arena, ACTOR)

	assert_str(_arena.run_placement.apply(_player, "str")).is_equal(RunPlacement.REASON_NO_LINK)
	assert_dict(PlacedLayer.entry_for(_arena.run_state.placed_layers, ACTOR)).is_equal(
		{"dex": 0, "str": 0, "wis": 0, "cha": 0, "con": 0, "lck": 0}
	)
	assert_int(_unspent()).is_equal(3)


func test_a_name_that_is_not_an_attribute_is_refused() -> void:
	_ready_body()

	_refused(RunPlacement.REASON_BAD_ATTRIBUTE, "luck")
	_refused(RunPlacement.REASON_BAD_ATTRIBUTE, "")


func test_a_body_that_has_not_reported_a_layer_is_refused_as_unreported() -> void:
	AttributePoints.award(_arena.run_state.attribute_points, ACTOR)
	LinkSupport.connect_oracle_link()

	_refused(RunPlacement.REASON_UNREPORTED)


func test_a_body_with_no_points_is_refused() -> void:
	_ready_body(0)

	_refused(RunPlacement.REASON_NO_POINTS)


func test_an_attribute_at_the_limit_is_refused() -> void:
	_ready_body(1, {"str": ContractAttributeChecks.PLACED_CEILING})

	_refused(RunPlacement.REASON_AT_LIMIT, "str")
	assert_str(_arena.run_placement.apply(_player, "dex")).is_empty()


func test_a_second_press_while_the_first_is_in_flight_is_refused_as_pending() -> void:
	_ready_body()
	assert_str(_arena.run_placement.apply(_player, "str")).is_empty()

	assert_str(_arena.run_placement.apply(_player, "dex")).is_equal(RunPlacement.REASON_PENDING)
	assert_array(_placements()).has_size(1)


func test_a_frame_that_could_not_be_sent_is_refused_as_send_failed() -> void:
	_ready_body()
	_arena.run_placement._send_frame = func(_payload: Dictionary) -> int: return 0

	assert_str(_arena.run_placement.apply(_player, "str")).is_equal(RunPlacement.REASON_SEND_FAILED)
	assert_bool(_arena.run_placement.is_pending(ACTOR)).is_false()


func test_each_reason_has_one_plain_line_and_an_unknown_one_reads_as_unavailable() -> void:
	var seen := {}
	for reason: String in [
		RunPlacement.REASON_IN_FIGHT,
		RunPlacement.REASON_UNAVAILABLE,
		RunPlacement.REASON_BAD_ATTRIBUTE,
		RunPlacement.REASON_NO_LINK,
		RunPlacement.REASON_UNREPORTED,
		RunPlacement.REASON_PENDING,
		RunPlacement.REASON_UNACKED,
		RunPlacement.REASON_NO_POINTS,
		RunPlacement.REASON_AT_LIMIT,
		RunPlacement.REASON_SEND_FAILED,
	]:
		var line := RunPlacement.refusal_text(reason)
		assert_bool(line.is_empty()).is_false()
		assert_bool(seen.has(line)).is_false()
		seen[line] = true
	assert_str(RunPlacement.refusal_text("nonsense")).is_equal(
		RunPlacement.refusal_text(RunPlacement.REASON_UNAVAILABLE)
	)
	assert_str(RunPlacement.refusal_text(RunPlacement.REASON_IN_FIGHT)).is_equal(
		"You cannot place points during a fight."
	)
	assert_str(RunPlacement.refusal_text(RunPlacement.REASON_NO_LINK)).is_equal(
		"Placing points needs the game server."
	)


func test_refusal_for_without_an_attribute_is_the_section_level_reason() -> void:
	_ready_body(1, {"str": ContractAttributeChecks.PLACED_CEILING})

	assert_str(_arena.run_placement.refusal_for(_player)).is_empty()
	assert_str(_arena.run_placement.refusal_for(_player, "str")).is_equal(
		RunPlacement.REASON_AT_LIMIT
	)
	assert_str(_arena.run_placement.refusal_for(_player, "luck")).is_equal(
		RunPlacement.REASON_BAD_ATTRIBUTE
	)


func test_refusal_for_on_a_non_authority_arena_skips_the_link_checks() -> void:
	LedgerSupport.award_and_store_baseline(_arena, ACTOR)
	assert_str(_arena.run_placement.refusal_for(_player)).is_equal(RunPlacement.REASON_NO_LINK)

	_arena.set_multiplayer_authority(2)

	assert_str(_arena.run_placement.refusal_for(_player)).is_empty()
	_arena.set_multiplayer_authority(1)


# --- an accepted request and the answers --------------------------------------


func test_an_accepted_request_sends_one_frame_and_leaves_the_ledger_alone() -> void:
	_ready_body()

	assert_str(_arena.run_placement.apply(_player, "str")).is_empty()

	var frames := _placements()
	assert_array(frames).has_size(1)
	var payload: Dictionary = frames[0]["payload"]
	assert_int(int(payload["points"])).is_equal(1)
	assert_str(str(payload["attribute"])).is_equal("str")
	assert_str(str(payload["actor"])).is_equal(ACTOR)
	assert_int(int(payload["level_up_ordinal"])).is_equal(
		AttributePoints.ordinal_for(_arena.run_state.attribute_points, ACTOR)
	)
	assert_int(_unspent()).is_equal(3)
	assert_bool(_arena.run_placement.is_pending(ACTOR)).is_true()
	var expected := RunPlacement.sent_log_line(ACTOR, "str", 1, int(frames[0]["seq"]), 0)
	assert_array(_log.matching(expected)).has_size(1)


func test_a_refresh_before_the_covering_ack_does_not_conclude_but_spends_once() -> void:
	_ready_body()
	_arena.run_placement.apply(_player, "str")
	_placements()

	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"str": 1}, false)

	assert_bool(_arena.run_placement.is_pending(ACTOR)).is_true()
	assert_array(_stages).is_empty()
	assert_int(_layer("str")).is_equal(1)
	assert_int(_unspent()).is_equal(2)
	assert_int(_sync_count).is_equal(1)


func test_the_ack_then_a_grown_layer_concludes_landed_with_no_double_spend() -> void:
	_ready_body()
	_arena.run_placement.apply(_player, "str")
	_placements()

	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"str": 1})

	assert_array(_stage_names()).is_equal([RunPlacement.STAGE_LANDED])
	assert_bool(_arena.run_placement.is_pending(ACTOR)).is_false()
	assert_int(_unspent()).is_equal(2)
	assert_int(_sync_count).is_equal(1)
	assert_array(_log.matching(AttributePoints.spend_log_line(ACTOR, 1, 2))).has_size(1)


func test_the_ack_after_an_ackless_refresh_already_carried_the_growth_does_not_spend_twice(
) -> void:
	_ready_body()
	_arena.run_placement.apply(_player, "str")
	_placements()
	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"str": 1}, false)
	assert_int(_sync_count).is_equal(1)

	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"str": 1})

	assert_array(_stage_names()).is_equal([RunPlacement.STAGE_LANDED])
	assert_int(_unspent()).is_equal(2)
	assert_int(_sync_count).is_equal(2)


func test_the_ack_with_an_unchanged_layer_is_not_landed() -> void:
	_ready_body()
	_arena.run_placement.apply(_player, "str")
	_placements()

	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"str": 0})

	assert_array(_stage_names()).is_equal([RunPlacement.STAGE_NOT_LANDED])
	assert_int(_unspent()).is_equal(3)
	assert_bool(_arena.run_placement.is_pending(ACTOR)).is_false()
	assert_array(_log.matching(RunPlacement.not_placed_log_line(ACTOR, "str", 0, 0))).has_size(1)
	assert_str(_arena.run_placement.apply(_player, "dex")).is_empty()


# --- the wall-clock bounds and the settling hold ------------------------------


func test_with_no_ack_the_first_bound_keeps_the_record_and_holds_the_next_press() -> void:
	_ready_body()
	_arena.run_placement.apply(_player, "str")
	var frames := _placements()
	var last := OracleLink.buffer().last_seq()

	_poll(_clock_ms + RunPlacement.PLACEMENT_WAIT_MS - 1)
	assert_array(_stages).is_empty()
	assert_str(_arena.run_placement.refusal_for(_player)).is_equal(RunPlacement.REASON_PENDING)

	_poll(1000 + RunPlacement.PLACEMENT_WAIT_MS)

	assert_array(_stage_names()).is_equal([RunPlacement.STAGE_TIMED_OUT])
	assert_int(_unspent()).is_equal(3)
	var unanswered := RunPlacement.unanswered_log_line(ACTOR, "str", RunPlacement.PLACEMENT_WAIT_MS)
	assert_array(_log.matching(unanswered)).has_size(1)
	assert_bool(_arena.run_placement.is_pending(ACTOR)).is_false()
	assert_str(_arena.run_placement.apply(_player, "dex")).is_equal(RunPlacement.REASON_UNACKED)
	assert_int(OracleLink.buffer().last_seq()).is_equal(last)
	assert_array(frames).has_size(1)
	assert_bool(OracleLink.buffer().has_pending_for("placement", ACTOR)).is_true()
	assert_array(_log.matching(RunPlacement.held_log_line(ACTOR, "dex"))).has_size(1)


func test_the_no_ack_hold_has_no_outer_bound() -> void:
	_ready_body()
	_arena.run_placement.apply(_player, "str")
	_poll(1000 + RunPlacement.PLACEMENT_WAIT_MS)
	assert_array(_stages).has_size(1)

	_poll(_clock_ms + 10 * RunPlacement.PLACEMENT_WAIT_MS)

	assert_array(_stages).has_size(1)
	assert_str(_arena.run_placement.refusal_for(_player)).is_equal(RunPlacement.REASON_UNACKED)
	assert_array(_log.matching("is open again")).is_empty()


func test_after_the_no_ack_hold_an_ack_without_a_refresh_settles_then_reopens() -> void:
	_ready_body()
	_arena.run_placement.apply(_player, "str")
	_placements()
	_poll(1000 + RunPlacement.PLACEMENT_WAIT_MS)
	_peer = LinkSupport.reconnect_link(_peer)
	LinkSupport.cover_run_start(_peer)
	var last := OracleLink.buffer().last_seq()

	assert_str(_arena.run_placement.apply(_player, "dex")).is_equal(RunPlacement.REASON_PENDING)
	assert_int(OracleLink.buffer().last_seq()).is_equal(last)
	assert_bool(_arena.run_placement.is_pending(ACTOR)).is_true()

	var settle_from := _clock_ms + 50
	_poll(settle_from)
	_poll(settle_from + RunPlacement.SETTLE_MS - 1)
	assert_bool(_arena.run_placement.is_pending(ACTOR)).is_true()

	_poll(settle_from + RunPlacement.SETTLE_MS)

	assert_bool(_arena.run_placement.is_pending(ACTOR)).is_false()
	assert_array(_stage_names()).is_equal(
		[RunPlacement.STAGE_TIMED_OUT, RunPlacement.STAGE_TIMED_OUT]
	)
	var unsettled := RunPlacement.unsettled_log_line(ACTOR, "str", RunPlacement.SETTLE_MS)
	assert_array(_log.matching(unsettled)).has_size(1)
	assert_str(_arena.run_placement.apply(_player, "dex")).is_empty()
	assert_int(OracleLink.buffer().last_seq()).is_equal(last + 1)


func test_the_answering_refresh_inside_the_settle_bound_ends_the_hold() -> void:
	_ready_body()
	_arena.run_placement.apply(_player, "str")
	_placements()
	LinkSupport.cover_run_start(_peer)
	_poll(_clock_ms + 10)

	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"str": 1}, false)

	assert_array(_stage_names()).is_equal([RunPlacement.STAGE_LANDED])
	assert_int(_unspent()).is_equal(2)
	assert_array(_log.matching("is open again")).is_empty()
	assert_str(_arena.run_placement.apply(_player, "dex")).is_empty()


func test_an_unchanged_refresh_inside_the_settle_bound_reopens_as_not_landed() -> void:
	_ready_body()
	_arena.run_placement.apply(_player, "str")
	_placements()
	LinkSupport.cover_run_start(_peer)
	_poll(_clock_ms + 10)

	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"str": 0}, false)

	assert_array(_stage_names()).is_equal([RunPlacement.STAGE_NOT_LANDED])
	assert_str(_arena.run_placement.apply(_player, "dex")).is_empty()


func test_a_silent_refusal_ends_the_record_one_settle_bound_after_the_ack() -> void:
	_ready_body()
	_arena.run_placement.apply(_player, "str")
	_placements()
	# Past the first bound with no ack: advancing the clock alone ends nothing.
	_poll(1050)
	LinkSupport.cover_run_start(_peer)
	_poll(1050)
	_poll(1050 + RunPlacement.SETTLE_MS - 1)
	assert_bool(_arena.run_placement.is_pending(ACTOR)).is_true()

	_poll(1050 + RunPlacement.SETTLE_MS)

	assert_bool(_arena.run_placement.is_pending(ACTOR)).is_false()
	assert_array(_stage_names()).is_equal([RunPlacement.STAGE_TIMED_OUT])
	assert_int(_unspent()).is_equal(3)


func test_with_no_ack_the_settle_bound_never_starts() -> void:
	_ready_body()
	_arena.run_placement.apply(_player, "str")

	_poll(1000 + RunPlacement.SETTLE_MS + 5)

	assert_array(_stages).is_empty()
	assert_bool(_arena.run_placement.is_pending(ACTOR)).is_true()


func test_a_press_between_the_ack_and_the_refresh_is_refused_and_the_refresh_spends_once() -> void:
	_ready_body()
	_arena.run_placement.apply(_player, "str")
	_placements()
	LinkSupport.cover_run_start(_peer)

	assert_str(_arena.run_placement.apply(_player, "dex")).is_equal(RunPlacement.REASON_PENDING)
	assert_array(_placements()).has_size(1)

	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"str": 1}, false)

	assert_int(_unspent()).is_equal(2)
	assert_array(_placements()).has_size(1)


func test_a_refresh_after_the_settle_bound_dropped_the_record_still_spends_once() -> void:
	_ready_body()
	_arena.run_placement.apply(_player, "str")
	_placements()
	LinkSupport.cover_run_start(_peer)
	_poll(_clock_ms + 1)
	_poll(_clock_ms + RunPlacement.SETTLE_MS)
	assert_bool(_arena.run_placement.is_pending(ACTOR)).is_false()
	var syncs := _sync_count

	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"str": 1}, false)

	assert_int(_unspent()).is_equal(2)
	assert_int(_sync_count).is_equal(syncs + 1)


# --- the ledger moves only by observed growth ---------------------------------


func test_a_late_refresh_with_no_record_spends_and_syncs_once() -> void:
	_ready_body()

	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"dex": 1}, false)

	assert_int(_unspent()).is_equal(2)
	assert_int(_sync_count).is_equal(1)


func test_a_refresh_with_no_growth_and_no_record_syncs_nothing() -> void:
	_ready_body()

	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {}, false)

	assert_int(_unspent()).is_equal(3)
	assert_int(_sync_count).is_equal(0)


func test_growth_beyond_the_ledger_spends_what_is_held_and_logs_the_drift() -> void:
	_ready_body()

	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"dex": 5}, false)

	assert_int(_unspent()).is_equal(0)
	assert_array(_log.matching(AttributePoints.overgrowth_log_line(ACTOR, 5, 3))).has_size(1)
	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"dex": 9}, false)
	assert_int(_unspent()).is_equal(0)


func test_the_first_layer_a_body_reports_is_adopted_with_no_spend() -> void:
	AttributePoints.award(_arena.run_state.attribute_points, ACTOR)
	LinkSupport.connect_oracle_link()
	_seam(_arena)

	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"dex": 4}, false)

	assert_int(_layer("dex")).is_equal(4)
	assert_int(_unspent()).is_equal(3)


func test_a_shrinking_layer_is_adopted_with_no_refund() -> void:
	_ready_body(1, {"dex": 4})

	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"dex": 1}, false)

	assert_int(_layer("dex")).is_equal(1)
	assert_int(_unspent()).is_equal(3)


# --- a body that dies, leaves, or a run that restarts -------------------------


func test_a_death_drops_the_record_the_frames_and_the_layer_and_fences_the_old_refresh() -> void:
	_ready_body()
	_arena.run_placement.apply(_player, "str")
	_poll(1000 + RunPlacement.PLACEMENT_WAIT_MS)
	assert_bool(OracleLink.buffer().has_pending_for("placement", ACTOR)).is_true()
	var recorded := ContractFixtures.link_message_fixture(
		self, "valid", "37_death_keeps_a_skill.json"
	)
	var death: Dictionary = recorded["payload"]
	death["actor"] = ACTOR
	assert_bool(EventSink.submit_death(death)).is_true()
	OracleLink.poll(TestSupport.LINK_TICK)
	var death_seq := int(LinkSupport.sent_of_type(_peer, "death").back()["seq"])

	_arena.game_over._settle_one_death(_player)

	assert_dict(_arena.run_state.attribute_points).is_empty()
	assert_bool(PlacedLayer.is_reported(_arena.run_state.placed_layers, ACTOR)).is_false()
	assert_bool(_arena.run_placement.is_pending(ACTOR)).is_false()
	assert_bool(OracleLink.buffer().has_pending_for("placement", ACTOR)).is_false()
	assert_array(_log.matching(RunPlacement.forgot_log_line(ACTOR, "death", "str"))).has_size(1)
	# The pre-death refresh, before the death is acked, does not repopulate the layer.
	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"str": 1}, false)
	assert_bool(PlacedLayer.is_reported(_arena.run_state.placed_layers, ACTOR)).is_false()
	# After the death ack, the next refresh is a fresh baseline with no spend.
	LinkSupport.deliver_frame(_peer, LinkSupport.make_ack_frame(90, death_seq))
	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"str": 1}, false)
	assert_int(_layer("str")).is_equal(1)
	assert_dict(_arena.run_state.attribute_points).is_empty()


func test_a_body_that_leaves_loses_its_record_and_a_refresh_naming_it_is_ignored() -> void:
	_ready_body()
	_arena.run_placement.apply(_player, "str")
	_placements()

	_arena.run_level_up._forget_body(ACTOR)
	OracleLink.remove_hosted_actor(ACTOR)
	_player.get_parent().remove_child(_player)
	_player.free()

	assert_bool(_arena.run_placement.is_pending(ACTOR)).is_false()
	assert_array(_log.matching(RunPlacement.forgot_log_line(ACTOR, "left", "str"))).has_size(1)
	assert_bool(OracleLink.buffer().has_pending_for("placement", ACTOR)).is_false()
	LinkSupport.deliver_placed_refresh(_peer, ACTOR, {"str": 1}, false)
	assert_bool(PlacedLayer.is_reported(_arena.run_state.placed_layers, ACTOR)).is_false()


func test_a_forgotten_body_with_no_record_logs_nothing() -> void:
	_ready_body()

	_arena.run_placement.forget(ACTOR, AttributePoints.REASON_LEFT)

	assert_array(_log.matching("drops an in-flight placement")).is_empty()


func test_a_new_run_clears_the_layers() -> void:
	_ready_body()

	_arena.run_state.start_run(SEED + 1)

	assert_dict(_arena.run_state.placed_layers).is_empty()


func test_the_log_lines_are_pinned() -> void:
	assert_str(RunPlacement.sent_log_line(ACTOR, "str", 2, 7, 5)).is_equal(
		"progress: player:placer sends placement on str (ordinal 2, seq 7, layer total 5)"
	)
	assert_str(RunPlacement.not_placed_log_line(ACTOR, "str", 4, 5)).is_equal(
		"progress: player:placer placement on str not applied (layer total 4, was 5)"
	)
	(
		assert_str(RunPlacement.unanswered_log_line(ACTOR, "str", 10000))
		. is_equal(
			"progress: player:placer placement on str unanswered after 10000 ms; the next refresh settles it"
		)
	)
	assert_str(RunPlacement.forgot_log_line(ACTOR, "death", "str")).is_equal(
		"progress: player:placer death drops an in-flight placement on str"
	)
	assert_str(RunPlacement.held_log_line(ACTOR, "str")).is_equal(
		"progress: player:placer placement on str held: an earlier placement frame is not acked yet"
	)
	(
		assert_str(RunPlacement.unsettled_log_line(ACTOR, "str", 1000))
		. is_equal(
			"progress: player:placer placement on str unsettled 1000 ms after its ack; Place is open again"
		)
	)


# --- the remote client --------------------------------------------------------


func test_a_remote_request_gets_no_reply_until_a_stage_concludes() -> void:
	if not await _open_net():
		return
	_remote_ready()

	_net.client_arena.run_placement._request_placement.rpc_id(1, _client_body.actor_id, "str")
	await _net.pump_until(func() -> bool: return not _placements().is_empty())
	await _rpc_barrier()

	assert_array(_client_stages).is_empty()
	assert_array(_placements()).has_size(1)
	LinkSupport.deliver_placed_refresh(_peer, _guest.actor_id, {"str": 1})
	await _net.pump_until(func() -> bool: return not _client_stages.is_empty())

	(
		assert_array(_client_stages.map(func(entry: Array) -> String: return entry[1]))
		. is_equal([RunPlacement.STAGE_LANDED])
	)
	var client_run := _net.client_arena.run_state
	assert_int(PlacedLayer.value_for(client_run.placed_layers, _guest.actor_id, "str")).is_equal(1)
	assert_int(AttributePoints.unspent_for(client_run.attribute_points, _guest.actor_id)).is_equal(
		2
	)


func test_a_remote_refusal_carries_the_reason_and_the_snapshot() -> void:
	if not await _open_net():
		return
	_remote_ready(0)

	_net.client_arena.run_placement._request_placement.rpc_id(1, _client_body.actor_id, "str")
	await _net.pump_until(func() -> bool: return not _client_stages.is_empty())

	assert_array(_client_stages).is_equal(
		[[_client_body.actor_id, RunPlacement.STAGE_REFUSED, RunPlacement.REASON_NO_POINTS]]
	)
	assert_array(_placements()).is_empty()


func test_a_remote_press_while_the_host_holds_is_refused_as_pending() -> void:
	if not await _open_net():
		return
	_remote_ready()
	_net.client_arena.run_placement._request_placement.rpc_id(1, _client_body.actor_id, "str")
	await _net.pump_until(func() -> bool: return not _placements().is_empty())

	_net.client_arena.run_placement._request_placement.rpc_id(1, _client_body.actor_id, "dex")
	await _net.pump_until(func() -> bool: return not _client_stages.is_empty())

	assert_array(_client_stages).is_equal(
		[[_client_body.actor_id, RunPlacement.STAGE_REFUSED, RunPlacement.REASON_PENDING]]
	)
	assert_array(_placements()).has_size(1)


func test_a_forged_actor_id_is_logged_and_silent() -> void:
	if not await _open_net():
		return
	_remote_ready()

	_net.client_arena.run_placement._request_placement.rpc_id(1, "player:not-mine", "str")
	_net.client_arena.run_placement._request_placement.rpc_id(1, _client_body.actor_id, "dex")
	await _net.pump_until(func() -> bool: return not _placements().is_empty())

	var frames := _placements()
	assert_array(frames).has_size(1)
	assert_str(str(frames[0]["payload"]["attribute"])).is_equal("dex")
	assert_array(_client_stages).is_empty()


func test_the_forged_request_log_line_names_the_site() -> void:
	(
		assert_str(SenderGuard.refusal_line("_request_placement", 5, "player:x", 7))
		. is_equal(
			"authority: refused _request_placement: peer 5 named player:x, resolved body is owned by peer 7"
		)
	)


func test_the_request_on_a_non_authority_arena_does_nothing() -> void:
	_ready_body()
	_arena.set_multiplayer_authority(2)

	_arena.run_placement._request_placement(ACTOR, "str")

	_arena.set_multiplayer_authority(1)
	assert_array(_placements()).is_empty()


func test_a_reply_for_a_body_with_no_build_screen_does_not_error() -> void:
	if not await _open_net():
		return
	_remote_ready()
	var screen := _client_body.screens.build_screen()
	screen.get_parent().remove_child(screen)

	_net.server_arena.run_placement._send_result(
		_net.client_api.get_unique_id(), _guest.actor_id, RunPlacement.STAGE_LANDED, ""
	)
	await _rpc_barrier()

	assert_object(_client_body.screens.build_screen()).is_null()
	screen.free()


## Opens a server and one joined client; the authority's run begins and the
## client's floor is marked loaded. False (after failing) if the pair never came up.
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


## The guest's server-side body holds points and a baseline, the link is up, and the
## client's arena records every stage it is told.
func _remote_ready(level_ups := 1) -> void:
	LedgerSupport.award_and_store_baseline(_net.server_arena, _guest.actor_id, level_ups)
	LinkSupport.connect_oracle_link()
	_seam(_net.server_arena)
	_net.client_arena.run_placement.stage_reached.connect(
		func(actor_id: String, stage: String, reason: String) -> void:
			_client_stages.append([actor_id, stage, reason])
	)


## Waits until everything the authority sent before this call has landed on the
## client: reliable RPCs share one ordered channel.
func _rpc_barrier() -> void:
	var marker := _net.server_arena.run_state.experience + 37
	_net.server_arena.run_state.experience = marker
	_net.server_arena._sync_run_state_to(_guest)
	await _net.pump_until(func() -> bool: return _net.client_arena.run_state.experience >= marker)
	assert_int(_net.client_arena.run_state.experience).is_greater_equal(marker)
