extends GdUnitTestSuite

## The placed attribute layer the oracle reports (RFC 0017 B2, #1067):
## `RunState.placed_layers`, `actor_id -> {dex, str, wis, cha, con, lck}`, with
## the rules in `PlacedLayer`. Pure: a `RunState` and no arena.

const ACTOR := "player:a"

var _log: TestSupport.LogCapture


func before_test() -> void:
	_log = TestSupport.start_log_capture()


func after_test() -> void:
	TestSupport.stop_log_capture(_log)
	TestSupport.assert_input_flag_clear(self)


func test_store_normalises_json_floats_to_ints_and_fills_missing_keys_with_zero() -> void:
	var layers := {}

	var changed := PlacedLayer.store(layers, ACTOR, {"dex": 3.0, "str": 2.0})

	assert_bool(changed).is_true()
	assert_dict(PlacedLayer.entry_for(layers, ACTOR)).is_equal(
		{"dex": 3, "str": 2, "wis": 0, "cha": 0, "con": 0, "lck": 0}
	)
	assert_bool(PlacedLayer.entry_for(layers, ACTOR)["dex"] is int).is_true()


func test_store_reports_whether_anything_changed() -> void:
	var layers := {}
	PlacedLayer.store(layers, ACTOR, {"dex": 3})

	assert_bool(PlacedLayer.store(layers, ACTOR, {"dex": 3.0})).is_false()
	assert_bool(PlacedLayer.store(layers, ACTOR, {"dex": 4})).is_true()


func test_an_absent_entry_becoming_a_zero_layer_counts_as_a_change() -> void:
	var layers := {}

	assert_bool(PlacedLayer.store(layers, ACTOR, {})).is_true()
	assert_bool(PlacedLayer.is_reported(layers, ACTOR)).is_true()
	assert_int(PlacedLayer.total_for(layers, ACTOR)).is_equal(0)
	assert_bool(PlacedLayer.store(layers, ACTOR, {})).is_false()


func test_entry_for_returns_a_copy() -> void:
	var layers := {}
	PlacedLayer.store(layers, ACTOR, {"dex": 3})

	var copy := PlacedLayer.entry_for(layers, ACTOR)
	copy["dex"] = 99

	assert_int(PlacedLayer.value_for(layers, ACTOR, "dex")).is_equal(3)
	assert_dict(PlacedLayer.entry_for(layers, "player:nobody")).is_empty()


func test_clear_erases_one_body() -> void:
	var layers := {}
	PlacedLayer.store(layers, ACTOR, {"dex": 3})
	PlacedLayer.store(layers, "player:b", {"dex": 1})

	PlacedLayer.clear(layers, ACTOR)

	assert_bool(PlacedLayer.is_reported(layers, ACTOR)).is_false()
	assert_bool(PlacedLayer.is_reported(layers, "player:b")).is_true()


func test_an_absent_body_reads_zero_and_is_not_reported() -> void:
	assert_int(PlacedLayer.value_for({}, ACTOR, "dex")).is_equal(0)
	assert_int(PlacedLayer.total_for({}, ACTOR)).is_equal(0)
	assert_bool(PlacedLayer.is_reported({}, ACTOR)).is_false()
	assert_bool(PlacedLayer.at_limit({}, ACTOR, "dex")).is_false()


func test_total_for_sums_the_six() -> void:
	var layers := {}
	PlacedLayer.store(layers, ACTOR, {"dex": 3, "str": 2, "lck": 5})

	assert_int(PlacedLayer.total_for(layers, ACTOR)).is_equal(10)


func test_at_limit_is_true_only_at_the_placed_ceiling() -> void:
	var layers := {}
	PlacedLayer.store(layers, ACTOR, {"dex": ContractAttributeChecks.PLACED_CEILING - 1})
	assert_bool(PlacedLayer.at_limit(layers, ACTOR, "dex")).is_false()

	PlacedLayer.store(layers, ACTOR, {"dex": ContractAttributeChecks.PLACED_CEILING})

	assert_bool(PlacedLayer.at_limit(layers, ACTOR, "dex")).is_true()
	assert_bool(PlacedLayer.at_limit(layers, ACTOR, "str")).is_false()


func test_the_layer_round_trips_a_snapshot_and_resets_on_start_run() -> void:
	var source: RunState = auto_free(RunState.new())
	PlacedLayer.store(source.placed_layers, ACTOR, {"dex": 3})
	var snap := source.snapshot()
	assert_dict(snap[RunState.PLACED_LAYERS_KEY]).is_equal(source.placed_layers)

	var copy: RunState = auto_free(RunState.new())
	copy.apply_snapshot(snap)

	assert_int(PlacedLayer.value_for(copy.placed_layers, ACTOR, "dex")).is_equal(3)
	# A copy, not an alias.
	snap[RunState.PLACED_LAYERS_KEY][ACTOR]["dex"] = 99
	assert_int(PlacedLayer.value_for(source.placed_layers, ACTOR, "dex")).is_equal(3)

	source.start_run(1)
	assert_dict(source.placed_layers).is_empty()


func test_clear_attribute_points_also_erases_the_layer_and_emits_for_either_reason() -> void:
	var run: RunState = auto_free(RunState.new())
	var seen: Array = []
	run.attribute_points_cleared.connect(
		func(actor_id: String, reason: String) -> void: seen.append([actor_id, reason])
	)
	AttributePoints.award(run.attribute_points, ACTOR)
	PlacedLayer.store(run.placed_layers, ACTOR, {"dex": 3})

	run.clear_attribute_points(ACTOR, AttributePoints.REASON_DEATH)

	assert_bool(PlacedLayer.is_reported(run.placed_layers, ACTOR)).is_false()
	assert_array(seen).is_equal([[ACTOR, AttributePoints.REASON_DEATH]])
	PlacedLayer.store(run.placed_layers, "player:b", {"dex": 1})
	run.clear_attribute_points("player:b", AttributePoints.REASON_LEFT)
	assert_bool(PlacedLayer.is_reported(run.placed_layers, "player:b")).is_false()
	assert_array(seen).has_size(2)


func test_an_unknown_body_still_emits_and_the_drop_log_count_is_unchanged() -> void:
	var run: RunState = auto_free(RunState.new())
	var seen: Array = []
	run.attribute_points_cleared.connect(
		func(actor_id: String, reason: String) -> void: seen.append([actor_id, reason])
	)

	run.clear_attribute_points("player:nobody", AttributePoints.REASON_LEFT)

	assert_array(seen).is_equal([["player:nobody", AttributePoints.REASON_LEFT]])
	assert_array(_log.matching("drops attribute points")).is_empty()
