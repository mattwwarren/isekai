extends GdUnitTestSuite

# MotifMatcher is the authority's stateless approximation of the oracle's motif
# detection (D-PREDICT). These are port-parity tests: each case is transcribed
# from the shipped motif it names, and the expected verdict is the one
# `oracle/isekai_oracle/motifs/evaluators.py` reaches on the same window.
#
# Every window is passed newest-last, the shape `evaluators.py` documents, and
# matching is anchored on `window[-1]`. Gaps and spans count the acting body's
# own turns (`actor_turn`); `t_ticks` is stamped one nominal interval per turn
# only so the events look like the ones the verb controller emits.


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func _event(verb: String, actor_turn: int, overrides: Dictionary = {}) -> Dictionary:
	var base := {
		ContractVocabulary.EVENT_ID_FIELD: "%s-%d" % [verb, actor_turn],
		ContractVocabulary.EVENT_VERB_FIELD: verb,
		ContractVocabulary.EVENT_TICKS_FIELD: actor_turn * TimelineClock.BASE_INTERVAL_TICKS,
		ContractVocabulary.EVENT_ACTOR_TURN_FIELD: actor_turn,
	}
	for key in overrides:
		base[key] = overrides[key]
	return TestSupport.make_event(base)


func test_frequency_motif_fires_on_third_matching_verb_within_span() -> void:
	var window := [_event("dodge", 0), _event("dodge", 1), _event("dodge", 2)]

	var hit := MotifMatcher.evaluate(TestSupport.make_motif(), window)

	(
		assert_array(hit)
		. override_failure_message("dodge_burst is count: 3 inside span_turns: 3")
		. has_size(3)
	)


## The catalog's own `dodge_burst`, not `make_motif`'s hand copy: the shipped
## document carries `span_turns` and no authored window, reaches back its
## three-turn span (#442), and fires on three dodges on consecutive turns.
func test_the_shipped_dodge_burst_fires_on_consecutive_turns() -> void:
	var shipped := MotifCatalog.document_for("dodge_burst")
	var window := [_event("dodge", 0), _event("dodge", 1), _event("dodge", 2)]

	assert_int(MotifMatcher.window_turns(shipped)).is_equal(3)
	assert_bool(shipped.has("window_ticks")).is_false()
	assert_bool(shipped.has("window_ms")).is_false()
	assert_int(int(shipped["pattern"].get("span_turns", -1))).is_equal(3)
	assert_bool(shipped["pattern"].has("span_ms")).is_false()
	assert_array(MotifMatcher.evaluate(shipped, window)).has_size(3)


## Every shipped motif's window in the body's own turns, as the operator
## confirmed it (#442 R2). The oracle pins the same table in
## `test_window.py` (D-PREDICT): a sequence or social pattern reaches back its
## gap times its steps less one, a frequency pattern its span, a context
## pattern nothing.
func test_every_shipped_motifs_window_is_the_pinned_value() -> void:
	var pinned := {
		"crowd_intimidate": 0,
		"dodge_low_hp": 0,
		"jump_over_sweep": 0,
		"dodge_then_strike": 1,
		"parry_then_strike": 1,
		"sneak_observe": 2,
		"dodge_burst": 3,
		"observe_then_intimidate": 6,
		"observe_then_persuade": 6,
		"deceive_after_soothe": 9,
	}
	for motif_id: String in pinned:
		(
			assert_int(MotifMatcher.window_turns(MotifCatalog.document_for(motif_id)))
			. override_failure_message("%s window in turns" % motif_id)
			. is_equal(int(pinned[motif_id]))
		)


func test_a_three_step_sequence_reaches_back_two_gaps() -> void:
	var motif := {
		"id": "three_step",
		"kind": "sequence",
		"threshold": 1,
		"decay_half_life_s": 60,
		"pattern":
		{
			"steps": [{"verb": "dodge"}, {"verb": "dodge"}, {"verb": "strike"}],
			"max_gap_turns": 4,
		},
	}

	assert_int(MotifMatcher.window_turns(motif)).is_equal(8)


func test_an_unknown_kind_reaches_back_nothing() -> void:
	assert_int(MotifMatcher.window_turns({"kind": "nonsense", "pattern": {}})).is_equal(0)


func test_frequency_motif_does_not_fire_below_count() -> void:
	var window := [_event("dodge", 0), _event("dodge", 1)]

	assert_array(MotifMatcher.evaluate(TestSupport.make_motif(), window)).is_empty()


func test_frequency_motif_fires_with_the_oldest_use_at_exactly_the_span() -> void:
	var window := [_event("dodge", 0), _event("dodge", 2), _event("dodge", 3)]

	assert_array(MotifMatcher.evaluate(TestSupport.make_motif(), window)).has_size(3)


func test_frequency_motif_does_not_fire_when_the_span_excludes_the_earlier_uses() -> void:
	# Three dodges, but the oldest sits four turns back from the newest — past
	# the three-turn span, by the same `newest.actor_turn - event.actor_turn <=
	# span_turns` filter `evaluate_frequency` applies before it counts.
	var window := [_event("dodge", 0), _event("dodge", 3), _event("dodge", 4)]

	assert_array(MotifMatcher.evaluate(TestSupport.make_motif(), window)).is_empty()


func test_frequency_motif_does_not_fire_when_the_newest_verb_is_not_the_pattern_verb() -> void:
	var window := [_event("dodge", 0), _event("dodge", 1), _event("strike", 2)]

	assert_array(MotifMatcher.evaluate(TestSupport.make_motif(), window)).is_empty()


## The span counts the newest event's own body: another body's dodges, which
## the oracle folds into an observer's window (D-NPC), never make up the count.
func test_frequency_motif_counts_only_the_newest_events_body() -> void:
	var other := {"actor": "enemy:one"}
	var window := [_event("dodge", 0, other), _event("dodge", 1, other), _event("dodge", 1)]

	assert_array(MotifMatcher.evaluate(TestSupport.make_motif(), window)).is_empty()


## The span is turns, not ticks: three consecutive turns of a slow body fire
## however far apart the clock put them.
func test_frequency_motif_span_ignores_the_clock() -> void:
	var window := []
	for turn in 3:
		window.append(
			_event("dodge", turn, {"t_ticks": turn * 4 * TimelineClock.BASE_INTERVAL_TICKS})
		)

	assert_array(MotifMatcher.evaluate(TestSupport.make_motif(), window)).has_size(3)


## Transcribed from `oracle/isekai_oracle/motifs/dodge_low_hp.yaml`.
func _dodge_low_hp() -> Dictionary:
	return {
		"id": "dodge_low_hp",
		"kind": "context",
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


## The shipped `where`s are the condition vectors' `motif`-tagged rows (RFC 0012
## B7): each shipped document's `where` is the row's condition, and the motif
## fires on the row's ctx exactly when the row expects true, on both sides of
## its boundary. The oracle holds the same rows to its evaluator in
## `test_condition_vectors.py`, so a shipped `where` evaluates the same on both.
func test_every_shipped_where_fires_at_its_vector_boundary() -> void:
	var tagged := {}
	var cases: Array = ContractFixtures.condition_vectors(self).get("cases", [])
	for row: Dictionary in cases:
		if not row.has("motif"):
			continue
		var motif_id: String = row["motif"]
		var shipped := MotifCatalog.document_for(motif_id)
		var pattern: Dictionary = shipped.get("pattern", {})
		(
			assert_dict(pattern.get("where", {}))
			. override_failure_message("%s: the shipped where drifted from the vector" % row["id"])
			. is_equal(row["condition"])
		)
		var window := [
			_event(
				str(pattern.get("verb", "")),
				0,
				{"outcome": pattern.get("outcome", "success"), "ctx": row["ctx"]}
			)
		]
		(
			assert_int(MotifMatcher.evaluate(shipped, window).size())
			. override_failure_message("%s should fire: %s" % [row["id"], row["expect"]])
			. is_equal(1 if row["expect"] else 0)
		)
		var verdicts: Dictionary = tagged.get_or_add(motif_id, {})
		verdicts[row["expect"]] = true
	var with_where: Array = []
	for motif_id: String in MotifCatalog.motif_ids():
		if (MotifCatalog.document_for(motif_id).get("pattern", {}) as Dictionary).has("where"):
			with_where.append(motif_id)
	with_where.sort()
	var tagged_ids: Array = tagged.keys()
	tagged_ids.sort()
	assert_array(tagged_ids).is_equal(with_where)
	for motif_id: String in tagged:
		(
			assert_bool((tagged[motif_id] as Dictionary).has_all([true, false]))
			. override_failure_message("%s needs a row on each side of its boundary" % motif_id)
			. is_true()
		)


## Transcribed from `contract/fixtures/motif/valid/02_context.json` — the
## `{"all": [...]}` / `{"not": {...}}` tree, which is the only fixture that
## exercises more than a leaf.
func _condition_tree_motif() -> Dictionary:
	return {
		"id": "motif:dodge-under-quarter-hp",
		"kind": "context",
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


## See `TestSupport.make_dodge_then_strike_motif`.
func _dodge_then_strike() -> Dictionary:
	return TestSupport.make_dodge_then_strike_motif()


func test_sequence_motif_fires_on_ordered_steps_within_gap() -> void:
	var window := [_event("dodge", 0), _event("strike", 1)]

	assert_array(MotifMatcher.evaluate(_dodge_then_strike(), window)).has_size(2)


func test_sequence_motif_fires_on_the_same_turn() -> void:
	var window := [_event("dodge", 4), _event("strike", 4)]

	assert_array(MotifMatcher.evaluate(_dodge_then_strike(), window)).has_size(2)


func test_sequence_motif_fails_when_gap_exceeded() -> void:
	var window := [_event("dodge", 0), _event("strike", 2)]

	(
		assert_array(MotifMatcher.evaluate(_dodge_then_strike(), window))
		. override_failure_message("two turns between the steps exceeds max_gap_turns: 1")
		. is_empty()
	)


func test_sequence_motif_fails_when_the_steps_are_out_of_order() -> void:
	var window := [_event("strike", 0), _event("dodge", 1)]

	assert_array(MotifMatcher.evaluate(_dodge_then_strike(), window)).is_empty()


func test_sequence_motif_binds_the_most_recent_qualifying_step() -> void:
	# Two dodges before the strike: the match must bind the later one, the same
	# backwards walk `_match_backwards` performs.
	var window := [_event("dodge", 0), _event("dodge", 1), _event("strike", 2)]

	var hit := MotifMatcher.evaluate(_dodge_then_strike(), window)

	assert_array(hit).has_size(2)
	assert_int(hit[0]["actor_turn"]).is_equal(1)


## Port parity with the oracle, whose windows fold in events a body watched
## (D-NPC): another body's turn count shares no scale with this one, so its
## event between two steps neither ends the walk nor joins the match.
func test_sequence_motif_walks_only_the_closing_bodys_own_events() -> void:
	var watched := _event("strike", 3, {"actor": "enemy:one"})
	var window := [_event("dodge", 200), watched, _event("strike", 201)]

	var hit := MotifMatcher.evaluate(_dodge_then_strike(), window)

	assert_array(hit).has_size(2)
	assert_int(hit[0]["actor_turn"]).is_equal(200)


func test_sequence_motif_never_binds_another_bodys_step() -> void:
	var window := [_event("dodge", 5, {"actor": "enemy:one"}), _event("strike", 5)]

	assert_array(MotifMatcher.evaluate(_dodge_then_strike(), window)).is_empty()


## Transcribed from `oracle/isekai_oracle/motifs/observe_then_intimidate.yaml`.
func _observe_then_intimidate() -> Dictionary:
	return {
		"id": "observe_then_intimidate",
		"kind": "social",
		"threshold": 6,
		"decay_half_life_s": 240,
		"pattern":
		{
			"steps": [{"verb": "observe"}, {"verb": "intimidate"}],
			"same_target": true,
			"max_gap_turns": 6,
		},
	}


func test_social_motif_fires_when_both_steps_share_a_target() -> void:
	var window := [
		_event("observe", 0, {"target": "enemy:one"}),
		_event("intimidate", 2, {"target": "enemy:one"}),
	]

	assert_array(MotifMatcher.evaluate(_observe_then_intimidate(), window)).has_size(2)


func test_social_motif_requires_same_target() -> void:
	var window := [
		_event("observe", 0, {"target": "enemy:one"}),
		_event("intimidate", 2, {"target": "enemy:two"}),
	]

	(
		assert_array(MotifMatcher.evaluate(_observe_then_intimidate(), window))
		. override_failure_message("same_target: true must refuse two different targets")
		. is_empty()
	)


## D-WALL: the gap counts the body's own turns, never the clock. A slow body's
## very next decision is many ticks later and still inside a one-turn gap; a
## fast body two turns on is past it however few ticks that took.
func test_sequence_and_social_motifs_count_turns_not_ticks() -> void:
	var beat := TimelineClock.BASE_INTERVAL_TICKS
	var target := {"target": "enemy:one"}

	var slow_next_turn := [
		_event("dodge", 49, {"t_ticks": 0}), _event("strike", 50, {"t_ticks": 4 * beat})
	]
	var fast_two_turns := [
		_event("dodge", 49, {"t_ticks": 0}), _event("strike", 51, {"t_ticks": beat / 2})
	]
	var six_turns_social := [_event("observe", 10, target), _event("intimidate", 16, target)]
	var seven_turns_social := [_event("observe", 10, target), _event("intimidate", 17, target)]

	assert_array(MotifMatcher.evaluate(_dodge_then_strike(), slow_next_turn)).has_size(2)
	(
		assert_array(MotifMatcher.evaluate(_dodge_then_strike(), fast_two_turns))
		. override_failure_message("two turns is past max_gap_turns: 1, however few ticks")
		. is_empty()
	)
	assert_array(MotifMatcher.evaluate(_observe_then_intimidate(), six_turns_social)).has_size(2)
	(
		assert_array(MotifMatcher.evaluate(_observe_then_intimidate(), seven_turns_social))
		. override_failure_message("seven turns is past max_gap_turns: 6")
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
