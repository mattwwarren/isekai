extends GdUnitTestSuite

## The per-body attribute-point ledger a level-up fills (RFC 0017 / 0019 B1,
## #1066): `RunState.attribute_points`, `actor_id -> {ordinal, unspent}`, with
## the rules in `AttributePoints`. Pure ledger: a `RunState` and no arena. The
## arena-level award, death and departure cases are in
## `test_level_up_grants_points.gd`.

const ORACLE_PLACED := "oracle/isekai_oracle/domain/placed.py"

var _log: TestSupport.LogCapture


func before_test() -> void:
	_log = TestSupport.start_log_capture()


func after_test() -> void:
	TestSupport.stop_log_capture(_log)
	TestSupport.assert_input_flag_clear(self)


func test_award_raises_the_ordinal_and_three_points_each_time() -> void:
	var ledger := {}

	var first := AttributePoints.award(ledger, "player:a")
	var second := AttributePoints.award(ledger, "player:a")
	var third := AttributePoints.award(ledger, "player:a")

	assert_dict(first).is_equal({"ordinal": 1, "unspent": 3})
	assert_dict(second).is_equal({"ordinal": 2, "unspent": 6})
	assert_dict(third).is_equal({"ordinal": 3, "unspent": 9})
	assert_dict(ledger["player:a"]).is_equal(third)


func test_the_ledger_keys_are_the_two_b2_reads() -> void:
	assert_str(AttributePoints.ORDINAL_KEY).is_equal("ordinal")
	assert_str(AttributePoints.UNSPENT_KEY).is_equal("unspent")
	assert_str(AttributePoints.REASON_DEATH).is_equal("death")
	assert_str(AttributePoints.REASON_LEFT).is_equal("left")


func test_two_bodies_are_independent() -> void:
	var ledger := {}

	AttributePoints.award(ledger, "player:a")
	AttributePoints.award(ledger, "player:a")
	AttributePoints.award(ledger, "player:b")

	assert_int(AttributePoints.ordinal_for(ledger, "player:a")).is_equal(2)
	assert_int(AttributePoints.unspent_for(ledger, "player:a")).is_equal(6)
	assert_int(AttributePoints.ordinal_for(ledger, "player:b")).is_equal(1)
	assert_int(AttributePoints.unspent_for(ledger, "player:b")).is_equal(3)


func test_an_unknown_body_reads_zero() -> void:
	assert_int(AttributePoints.ordinal_for({}, "player:nobody")).is_equal(0)
	assert_int(AttributePoints.unspent_for({}, "player:nobody")).is_equal(0)


func test_forget_returns_the_dropped_entry_and_erases_only_that_body() -> void:
	var ledger := {}
	AttributePoints.award(ledger, "player:a")
	AttributePoints.award(ledger, "player:a")
	AttributePoints.award(ledger, "player:b")

	var dropped := AttributePoints.forget(ledger, "player:a")

	assert_dict(dropped).is_equal({"ordinal": 2, "unspent": 6})
	assert_bool(ledger.has("player:a")).is_false()
	assert_int(AttributePoints.unspent_for(ledger, "player:b")).is_equal(3)
	assert_dict(AttributePoints.forget(ledger, "player:a")).is_empty()
	assert_dict(AttributePoints.forget(ledger, "player:nobody")).is_empty()


func test_clear_attribute_points_erases_one_body_and_logs_only_when_an_entry_was_there() -> void:
	var run: RunState = auto_free(RunState.new())
	AttributePoints.award(run.attribute_points, "player:a")
	AttributePoints.award(run.attribute_points, "player:b")

	run.clear_attribute_points("player:a", AttributePoints.REASON_DEATH)

	assert_bool(run.attribute_points.has("player:a")).is_false()
	assert_bool(run.attribute_points.has("player:b")).is_true()
	assert_array(_log.matching("drops attribute points")).has_size(1)
	assert_array(_log.matching("drops attribute points")).contains_exactly(
		[
			AttributePoints.forgotten_log_line(
				"player:a", {"ordinal": 1, "unspent": 3}, AttributePoints.REASON_DEATH
			)
		]
	)

	run.clear_attribute_points("player:a", AttributePoints.REASON_DEATH)
	run.clear_attribute_points("player:nobody", AttributePoints.REASON_LEFT)

	assert_array(_log.matching("drops attribute points")).has_size(1)


func test_the_ledger_round_trips_a_snapshot() -> void:
	var source: RunState = auto_free(RunState.new())
	AttributePoints.award(source.attribute_points, "player:a")
	AttributePoints.award(source.attribute_points, "player:a")
	var snap := source.snapshot()
	assert_dict(snap[RunState.ATTRIBUTE_POINTS_KEY]).is_equal(source.attribute_points)

	var copy: RunState = auto_free(RunState.new())
	copy.apply_snapshot(snap)

	assert_dict(copy.attribute_points).is_equal({"player:a": {"ordinal": 2, "unspent": 6}})
	# A copy, not an alias: the snapshot is wire data.
	snap[RunState.ATTRIBUTE_POINTS_KEY]["player:a"]["unspent"] = 99
	assert_int(AttributePoints.unspent_for(source.attribute_points, "player:a")).is_equal(6)


func test_a_non_dictionary_snapshot_value_leaves_the_ledger_as_it_was() -> void:
	var run: RunState = auto_free(RunState.new())
	AttributePoints.award(run.attribute_points, "player:a")
	var snap := run.snapshot()
	snap[RunState.ATTRIBUTE_POINTS_KEY] = "not a dictionary"

	run.apply_snapshot(snap)

	assert_dict(run.attribute_points).is_equal({"player:a": {"ordinal": 1, "unspent": 3}})


func test_start_run_clears_the_ledger_and_logs_only_when_it_was_not_empty() -> void:
	var run: RunState = auto_free(RunState.new())
	run.start_run(1)
	assert_array(_log.matching("run start drops attribute points")).is_empty()
	AttributePoints.award(run.attribute_points, "player:a")
	AttributePoints.award(run.attribute_points, "player:b")

	run.start_run(2)

	assert_dict(run.attribute_points).is_empty()
	assert_array(_log.matching("run start drops attribute points")).contains_exactly(
		[AttributePoints.dropped_log_line(2)]
	)


func test_points_per_level_up_is_three_and_matches_the_oracle() -> void:
	assert_int(AttributePoints.POINTS_PER_LEVEL_UP).is_equal(3)
	var path := "%s/%s" % [ContractLoader.contract_dir().get_base_dir(), ORACLE_PLACED]
	var file := FileAccess.open(path, FileAccess.READ)
	assert_object(file).is_not_null()
	if file == null:
		return
	var matched := RegEx.create_from_string("(?m)^POINTS_PER_LEVEL_UP\\s*=\\s*(\\d+)")
	var found := matched.search(file.get_as_text())
	assert_object(found).is_not_null()
	if found != null:
		assert_int(int(found.get_string(1))).is_equal(AttributePoints.POINTS_PER_LEVEL_UP)


func test_the_log_lines_are_pinned() -> void:
	assert_str(AttributePoints.award_log_line("player:a", {"ordinal": 2, "unspent": 6})).is_equal(
		"progress: player:a level-up 2 awards 3 attribute point(s), 6 unspent"
	)
	(
		assert_str(
			AttributePoints.forgotten_log_line("player:a", {"ordinal": 2, "unspent": 6}, "death")
		)
		. is_equal("progress: player:a death drops attribute points ordinal=2 unspent=6")
	)
	(
		assert_str(
			AttributePoints.forgotten_log_line("player:a", {"ordinal": 1, "unspent": 3}, "left")
		)
		. is_equal("progress: player:a left drops attribute points ordinal=1 unspent=3")
	)
	assert_str(AttributePoints.dropped_log_line(2)).is_equal(
		"progress: run start drops attribute points for 2 body(ies)"
	)


func test_spend_lowers_unspent_keeps_the_ordinal_and_returns_what_it_took() -> void:
	var ledger := {}
	AttributePoints.award(ledger, "player:a")
	AttributePoints.award(ledger, "player:a")

	var taken := AttributePoints.spend(ledger, "player:a", 2)

	assert_int(taken).is_equal(2)
	assert_int(AttributePoints.unspent_for(ledger, "player:a")).is_equal(4)
	assert_int(AttributePoints.ordinal_for(ledger, "player:a")).is_equal(2)


func test_spend_clamps_at_what_is_unspent() -> void:
	var ledger := {}
	AttributePoints.award(ledger, "player:a")

	assert_int(AttributePoints.spend(ledger, "player:a", 5)).is_equal(3)
	assert_int(AttributePoints.unspent_for(ledger, "player:a")).is_equal(0)
	assert_int(AttributePoints.spend(ledger, "player:a", 1)).is_equal(0)
	assert_int(AttributePoints.unspent_for(ledger, "player:a")).is_equal(0)


func test_spend_of_nothing_or_less_takes_nothing() -> void:
	var ledger := {}
	AttributePoints.award(ledger, "player:a")

	assert_int(AttributePoints.spend(ledger, "player:a", 0)).is_equal(0)
	assert_int(AttributePoints.spend(ledger, "player:a", -2)).is_equal(0)
	assert_int(AttributePoints.unspent_for(ledger, "player:a")).is_equal(3)


func test_spend_for_an_unknown_body_does_nothing() -> void:
	var ledger := {}

	assert_int(AttributePoints.spend(ledger, "player:nobody", 1)).is_equal(0)
	assert_bool(ledger.is_empty()).is_true()


func test_the_spend_log_lines_are_pinned_and_hold_no_retired_pattern() -> void:
	var spent := AttributePoints.spend_log_line("player:a", 1, 2)
	var over := AttributePoints.overgrowth_log_line("player:a", 5, 3)

	assert_str(spent).is_equal("progress: player:a places 1 attribute point(s), 2 unspent")
	assert_str(over).is_equal("progress: player:a layer grew by 5, ledger held 3 unspent")
	assert_bool(spent.contains("%d point") or over.contains("1 point")).is_false()
