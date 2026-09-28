extends GdUnitTestSuite

# MotifMatcher is the authority's stateless approximation of the oracle's motif
# detection (D-PREDICT). These are port-parity tests: each case is transcribed
# from the shipped motif it names, and the expected verdict is the one
# `oracle/isekai_oracle/motifs/evaluators.py` reaches on the same window.
#
# Every window is passed newest-last, the shape `evaluators.py` documents, and
# matching is anchored on `window[-1]`.


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func _event(verb: String, t_ms: int, overrides: Dictionary = {}) -> Dictionary:
	var base := {"id": "%s-%d" % [verb, t_ms], "verb": verb, "t_ms": t_ms}
	for key in overrides:
		base[key] = overrides[key]
	return TestSupport.make_event(base)


func test_frequency_motif_fires_on_third_matching_verb_within_span() -> void:
	var window := [_event("dodge", 0), _event("dodge", 400), _event("dodge", 800)]

	var hit := MotifMatcher.evaluate(TestSupport.make_motif(), window)

	(
		assert_array(hit)
		. override_failure_message("dodge_burst is count: 3 inside span_ms: 2000")
		. has_size(3)
	)


## The catalog's own `dodge_burst`, not `make_motif`'s hand copy: the shipped
## document now carries `window_ticks`, at one tick per nominal millisecond, and
## still fires on the same three dodges.
func test_the_shipped_dodge_burst_still_fires_after_its_window_became_ticks() -> void:
	var shipped := MotifCatalog.document_for("dodge_burst")
	var window := [_event("dodge", 0), _event("dodge", 400), _event("dodge", 800)]

	assert_int(int(shipped.get("window_ticks", -1))).is_equal(2000)
	assert_bool(shipped.has("window_ms")).is_false()
	assert_array(MotifMatcher.evaluate(shipped, window)).has_size(3)


func test_frequency_motif_does_not_fire_below_count() -> void:
	var window := [_event("dodge", 0), _event("dodge", 400)]

	assert_array(MotifMatcher.evaluate(TestSupport.make_motif(), window)).is_empty()


func test_frequency_motif_does_not_fire_when_the_span_excludes_the_earlier_uses() -> void:
	# Three dodges, but the oldest two sit outside the 2000ms span measured back
	# from the newest — the same `newest.t_ms - event.t_ms <= span_ms` filter
	# `evaluate_frequency` applies before it counts.
	var window := [_event("dodge", 0), _event("dodge", 400), _event("dodge", 5000)]

	assert_array(MotifMatcher.evaluate(TestSupport.make_motif(), window)).is_empty()


func test_frequency_motif_does_not_fire_when_the_newest_verb_is_not_the_pattern_verb() -> void:
	var window := [_event("dodge", 0), _event("dodge", 400), _event("strike", 800)]

	assert_array(MotifMatcher.evaluate(TestSupport.make_motif(), window)).is_empty()


## Transcribed from `oracle/isekai_oracle/motifs/dodge_low_hp.yaml`.
func _dodge_low_hp() -> Dictionary:
	return {
		"id": "dodge_low_hp",
		"kind": "context",
		"window_ms": 1000,
		"threshold": 8,
		"decay_half_life_s": 180,
		"pattern": {"verb": "dodge", "where": {"field": "hp_pct", "op": "lt", "value": 25}},
	}


func test_context_motif_fires_on_matching_verb_and_condition() -> void:
	var window := [_event("dodge", 0, {"ctx": TestSupport.make_ctx({"hp_pct": 12.0})})]

	assert_array(MotifMatcher.evaluate(_dodge_low_hp(), window)).has_size(1)


func test_context_motif_does_not_fire_when_the_condition_is_unmet() -> void:
	var window := [_event("dodge", 0, {"ctx": TestSupport.make_ctx({"hp_pct": 80.0})})]

	assert_array(MotifMatcher.evaluate(_dodge_low_hp(), window)).is_empty()


func test_context_motif_does_not_fire_when_the_outcome_is_wrong() -> void:
	# `jump_over_sweep`'s shape: a context pattern that also pins `outcome`.
	var motif := {
		"id": "jump_over_sweep",
		"kind": "context",
		"window_ms": 1000,
		"threshold": 8,
		"decay_half_life_s": 120,
		"pattern":
		{
			"verb": "jump",
			"outcome": "success",
			"where": {"field": "telegraph_tier", "op": "ge", "value": 1},
		},
	}
	var ctx := TestSupport.make_ctx({"telegraph_tier": 2})
	var window := [_event("jump", 0, {"outcome": "fail", "ctx": ctx})]

	assert_array(MotifMatcher.evaluate(motif, window)).is_empty()


## Transcribed from `contract/fixtures/motif/valid/02_context.json` — the
## `{"all": [...]}` / `{"not": {...}}` tree, which is the only fixture that
## exercises more than a leaf.
func _condition_tree_motif() -> Dictionary:
	return {
		"id": "motif:dodge-under-quarter-hp",
		"kind": "context",
		"window_ms": 10000,
		"threshold": 5,
		"decay_half_life_s": 900,
		"pattern":
		{
			"verb": "dodge",
			"outcome": "success",
			"where":
			{
				"all":
				[
					{"field": "hp_pct", "op": "lt", "value": 25},
					{"not": {"field": "enemies_in_range", "op": "eq", "value": 0}},
				]
			},
		},
	}


func test_context_motif_respects_all_any_not_condition_tree() -> void:
	var matching := TestSupport.make_ctx({"hp_pct": 10.0, "enemies_in_range": 2})
	var window := [_event("dodge", 0, {"ctx": matching})]

	assert_array(MotifMatcher.evaluate(_condition_tree_motif(), window)).has_size(1)


func test_a_not_branch_refuses_what_its_inner_condition_accepts() -> void:
	# hp_pct still qualifies; the `not` branch is what refuses it.
	var refused := TestSupport.make_ctx({"hp_pct": 10.0, "enemies_in_range": 0})
	var window := [_event("dodge", 0, {"ctx": refused})]

	assert_array(MotifMatcher.evaluate(_condition_tree_motif(), window)).is_empty()


func test_an_any_branch_fires_on_either_side() -> void:
	var motif := _condition_tree_motif()
	motif["pattern"] = {
		"verb": "dodge",
		"outcome": "success",
		"where":
		{
			"any":
			[
				{"field": "hp_pct", "op": "lt", "value": 25},
				{"field": "enemies_in_range", "op": "ge", "value": 3},
			]
		},
	}
	var ctx := TestSupport.make_ctx({"hp_pct": 90.0, "enemies_in_range": 4})
	var window := [_event("dodge", 0, {"ctx": ctx})]

	assert_array(MotifMatcher.evaluate(motif, window)).has_size(1)


## Transcribed from `oracle/isekai_oracle/motifs/dodge_then_strike.yaml`.
func _dodge_then_strike() -> Dictionary:
	return {
		"id": "dodge_then_strike",
		"kind": "sequence",
		"window_ms": 2000,
		"threshold": 12,
		"decay_half_life_s": 120,
		"pattern": {"steps": [{"verb": "dodge"}, {"verb": "strike"}], "max_gap_ms": 500},
	}


func test_sequence_motif_fires_on_ordered_steps_within_gap() -> void:
	var window := [_event("dodge", 0), _event("strike", 300)]

	assert_array(MotifMatcher.evaluate(_dodge_then_strike(), window)).has_size(2)


func test_sequence_motif_fails_when_gap_exceeded() -> void:
	var window := [_event("dodge", 0), _event("strike", 900)]

	(
		assert_array(MotifMatcher.evaluate(_dodge_then_strike(), window))
		. override_failure_message("900ms between the steps exceeds max_gap_ms: 500")
		. is_empty()
	)


func test_sequence_motif_fails_when_the_steps_are_out_of_order() -> void:
	var window := [_event("strike", 0), _event("dodge", 300)]

	assert_array(MotifMatcher.evaluate(_dodge_then_strike(), window)).is_empty()


func test_sequence_motif_binds_the_most_recent_qualifying_step() -> void:
	# Two dodges before the strike: the match must bind the later one, the same
	# backwards walk `_match_backwards` performs.
	var window := [_event("dodge", 0), _event("dodge", 200), _event("strike", 400)]

	var hit := MotifMatcher.evaluate(_dodge_then_strike(), window)

	assert_array(hit).has_size(2)
	assert_int(hit[0]["t_ms"]).is_equal(200)


## Transcribed from `oracle/isekai_oracle/motifs/observe_then_intimidate.yaml`.
func _observe_then_intimidate() -> Dictionary:
	return {
		"id": "observe_then_intimidate",
		"kind": "social",
		"window_ms": 8000,
		"threshold": 6,
		"decay_half_life_s": 240,
		"pattern":
		{
			"steps": [{"verb": "observe"}, {"verb": "intimidate"}],
			"same_target": true,
			"max_gap_ms": 4000,
		},
	}


func test_social_motif_fires_when_both_steps_share_a_target() -> void:
	var window := [
		_event("observe", 0, {"target": "enemy:one"}),
		_event("intimidate", 1000, {"target": "enemy:one"}),
	]

	assert_array(MotifMatcher.evaluate(_observe_then_intimidate(), window)).has_size(2)


func test_social_motif_requires_same_target() -> void:
	var window := [
		_event("observe", 0, {"target": "enemy:one"}),
		_event("intimidate", 1000, {"target": "enemy:two"}),
	]

	(
		assert_array(MotifMatcher.evaluate(_observe_then_intimidate(), window))
		. override_failure_message("same_target: true must refuse two different targets")
		. is_empty()
	)


## D-WALL (settled ALT-b): Events carry run-clock ticks, not wall milliseconds —
## anywhere on a run's clock, a decision `BASE_INTERVAL_TICKS` apart at speed
## 1.0, and two verbs with no step between them on one tick. `max_gap_ms` is read
## as ticks unchanged, and only differences are compared, so a sequence or
## social motif still binds inside its gap and still refuses one past it.
func test_sequence_and_social_motifs_read_clock_tick_stamps() -> void:
	var beat := TimelineClock.BASE_INTERVAL_TICKS
	var at := 49 * beat
	var target := {"target": "enemy:one"}

	var same_tick := [_event("dodge", at), _event("strike", at)]
	var two_beats := [_event("dodge", at), _event("strike", at + 2 * beat)]
	var one_beat_social := [_event("observe", at, target), _event("intimidate", at + beat, target)]
	var six_beats_social := [
		_event("observe", at, target), _event("intimidate", at + 6 * beat, target)
	]

	assert_array(MotifMatcher.evaluate(_dodge_then_strike(), same_tick)).has_size(2)
	(
		assert_array(MotifMatcher.evaluate(_dodge_then_strike(), two_beats))
		. override_failure_message("two beats is %d ticks, past max_gap_ms: 500" % (2 * beat))
		. is_empty()
	)
	assert_array(MotifMatcher.evaluate(_observe_then_intimidate(), one_beat_social)).has_size(2)
	(
		assert_array(MotifMatcher.evaluate(_observe_then_intimidate(), six_beats_social))
		. override_failure_message("six beats is %d ticks, past max_gap_ms: 4000" % (6 * beat))
		. is_empty()
	)


func test_unknown_field_in_condition_evaluates_false_not_error() -> void:
	var motif := _dodge_low_hp()
	motif["pattern"] = {"verb": "dodge", "where": {"field": "nonexistent", "op": "lt", "value": 25}}
	var window := [_event("dodge", 0)]

	(
		assert_array(MotifMatcher.evaluate(motif, window))
		. override_failure_message("a ctx that does not carry the field has not satisfied it")
		. is_empty()
	)


func test_an_ordering_comparison_against_a_non_number_is_false_not_an_error() -> void:
	var condition := {"field": "target_kind", "op": "lt", "value": 25}

	assert_bool(MotifMatcher.evaluate_condition(condition, TestSupport.make_ctx())).is_false()


func test_a_membership_test_against_a_scalar_is_false_not_an_error() -> void:
	var condition := {"field": "hp_pct", "op": "in", "value": 25}

	assert_bool(MotifMatcher.evaluate_condition(condition, TestSupport.make_ctx())).is_false()


func test_a_membership_test_against_a_collection_reads_it() -> void:
	var condition := {"field": "target_kind", "op": "in", "value": ["hostile", "none"]}

	assert_bool(MotifMatcher.evaluate_condition(condition, TestSupport.make_ctx())).is_true()


func test_an_unknown_motif_kind_never_matches() -> void:
	var window := [_event("dodge", 0)]

	assert_array(MotifMatcher.evaluate({"kind": "nonsense", "pattern": {}}, window)).is_empty()


func test_an_empty_window_never_matches() -> void:
	assert_array(MotifMatcher.evaluate(TestSupport.make_motif(), [])).is_empty()
