extends GdUnitTestSuite

const S := preload("res://commitment/tests/commitment_support.gd")
const WAIT := {"kind": "wait"}


func _capture() -> PracticeEvidence:
	return PracticeEvidence.new(RecordCodec.session(true).path_join("attempt"))


func test_typed_canonical_disk_record() -> void:
	var path := RecordCodec.session(true).path_join("sample")
	var key := ["you", "A"]
	var record := {
		key: [Vector2(0.1, -7), Vector2i.LEFT, null, true, false, 0.1, -1, 9223372036854775807],
		"x": {}
	}
	assert_bool(RecordCodec.write(path, record)).is_true()
	var saved := RecordCodec.read(path)
	assert_dict(saved).is_equal(record)
	assert_str(RecordCodec.digest({"x": {}, key: record[key]})).is_equal(RecordCodec.digest(saved))
	assert_bool(saved[key][6] is int and saved[key][5] is float).is_true()
	assert_bool(RecordCodec.write(path, {"other": 1})).is_false()
	assert_bool(RecordCodec.write(path + "-bad", {"unsupported": self})).is_false()
	assert_dict(RecordCodec.decode(RecordCodec.encode({"list": ["unsupported"]}))).is_equal(
		{"list": ["unsupported"]}
	)
	for bad in ["[]", '["bad"]', '["d",[["x",true],["x",null]]]', '["i","1.5"]', '["v",1]']:
		assert_dict(RecordCodec.decode(bad)).is_empty()


func test_replay_fresh_inputs_only_and_repeat_receipts() -> void:
	for initial in [Practice.snapshot(), Practice.active(Practice.APPROACH, true)]:
		var record := _capture()
		var sim := (
			PracticeResolver.new({}, {}, record)
			if not initial.incoming
			else PracticeResolver.new(initial, {}, record)
		)
		var state: Dictionary = initial if not initial.incoming else sim.snapshot()
		var actions := [S.strike("A"), S.point(Vector2(64, 40))] if initial.incoming else ["A"]
		var chart := Practice.chart(state, actions)
		sim.preview(state, chart)
		assert_bool(sim.resolve(state, Practice.chart(state, [])).valid).is_false()
		assert_array(record.windows).is_empty()
		var first := sim.resolve(state, chart)
		assert_bool(first.valid).is_true()
		var second := S.play(sim, [WAIT] if initial.incoming else ["B"])
		assert_bool(second.valid).is_true()
		assert_dict(sim.resolve(state, chart)).is_equal(first)
		(
			assert_bool(
				(
					sim
					. resolve(
						state, Practice.chart(state, [S.strike("B")] if initial.incoming else ["B"])
					)
					. valid
				)
			)
			. is_false()
		)
		assert_int(record.windows.size()).is_equal(2)
		chart.clear()
		initial.hp.clear()
		assert_str(PracticeEvidence.replay(record.path)).is_empty()
		assert_int(record.windows[0].instants.back().tick).is_equal(
			record.windows[1].instants.front().tick
		)
		assert_str(record.windows[0].instants.back().batch).is_equal("boundary")


func test_first_private_and_witness_difference() -> void:
	var record := _capture()
	var sim := PracticeResolver.new(Practice.active(Practice.CHARGE), {}, record)
	S.play(sim, [S.reserve()])
	var window: Dictionary = record.windows[0]
	for field in ["authority", "you", "A", "missing", "extra", "queue"]:
		var changed := window.duplicate(true)
		var instant: Dictionary = changed.instants[1]
		match field:
			"missing":
				changed.instants.remove_at(1)
			"extra":
				changed.instants.insert(1, changed.instants[0])
			"authority":
				instant.authority = "bad"
			"queue":
				instant.private.queues["A"] = [WAIT]
			_:
				instant.witnesses[field].digest = "bad"
		var difference := PracticeEvidence.compare(window, changed)
		assert_str(difference).contains("ordinal 1")
		if field in ["you", "A"]:
			assert_str(difference).contains("witness " + field)
		else:
			assert_bool(difference.is_empty()).is_false()
	for field in ["format", "policy", "window"]:
		var header := record.header.duplicate(true)
		header.settings[field] = -1
		assert_str(PracticeEvidence.incompatible(header)).contains(field)
	assert_str(PracticeEvidence.incompatible({})).is_not_empty()
	assert_str(PracticeEvidence.replay(record.path + "/missing")).is_not_empty()


func test_locked_start_defeat_and_paid_carry() -> void:
	for end in [1399, 1400, 3000]:
		var initial := Practice.active(Practice.DUEL)
		var phases := {"A": S.hold(initial.positions.A, end)}
		if end == 3000:
			phases.you = S.hold(Vector2.ZERO, end)
			initial.carry = phases.you
			initial.ready = end
		var record := _capture()
		var sim := PracticeResolver.new(initial, phases, record)
		var plain := PracticeResolver.new(initial, phases)
		phases.A.end = 5
		assert_dict(sim.snapshot()).is_equal(plain.snapshot())
		if end == 3000:
			assert_int(record.windows.size()).is_equal(2)
			assert_dict(record.windows[0].chart).is_empty()
		assert_dict(S.play(sim, [S.dodge(1000 if end == 3000 else 1400)])).is_equal(
			S.play(plain, [S.dodge(1000 if end == 3000 else 1400)])
		)
		assert_dict(sim._receipts).is_equal(plain._receipts)
		assert_str(PracticeEvidence.replay(record.path)).is_empty()
	var lethal := Practice.active(Practice.CHARGE)
	lethal.player_hp = 1.0
	var evidence := _capture()
	var outcome := S.play(PracticeResolver.new(lethal, {}, evidence), [WAIT])
	assert_str(outcome.state.terminal).is_equal("defeat")
	assert_int(evidence.windows[0].instants.back().tick).is_equal(outcome.state.tick)
	assert_str(PracticeEvidence.replay(evidence.path)).is_empty()


func test_unseen_changes_private_stream_only() -> void:
	var baseline := {}
	var decisions := []
	for change in ["base", "position", "order", "seed"]:
		var initial := Practice.active(Practice.FLANK)
		initial.hp = {"D": 10.0}
		initial.positions = {"D": Vector2(144 if change == "position" else 112, 0)}
		if change == "seed":
			initial.seed = 29
		var record := _capture()
		var sim := PracticeResolver.new(initial, {}, record)
		sim._charts.D = [
			{"kind": "step", "direction": Vector2i.RIGHT} if change == "order" else WAIT, WAIT
		]
		var view := sim.snapshot()
		var current := [
			view,
			sim.preview(view, Practice.chart(view, [WAIT])),
			sim.preview(view, Practice.chart(view, [S.strike("D")]))
		]
		for tactic in ["nearest", "intercept"]:
			current.append(PracticePilot.choose(PracticeWitness.pilot(view), [], tactic))
		current.append(S.play(sim, [WAIT]).trace)
		var disk := RecordCodec.read(record.path + "/window-0.json")
		var start: Dictionary = disk.instants.front()
		if change == "base":
			baseline = start
			decisions = current
		else:
			assert_str(start.authority).is_not_equal(baseline.authority)
			assert_dict(start.witnesses.you).is_equal(baseline.witnesses.you)
			assert_array(current).is_equal(decisions)


func test_submission_matrix_and_clear_drain() -> void:
	var baseline := {}
	for reversed in [false, true]:
		for reverse_batch in [false, true]:
			for duplicate in [false, true]:
				var initial := Practice.active(Practice.APPROACH, true)
				var record := PracticeEvidence.new()
				var sim := PracticeResolver.new(
					S.reverse_rank(initial) if reversed else initial, {}, record, reverse_batch
				)
				var state := sim.snapshot()
				var chart := Practice.chart(state, ["A", "B", "C", "D"].map(S.strike).map(S.push))
				var result := sim.resolve(state, chart)
				if duplicate:
					assert_dict(sim.resolve(state, chart)).is_equal(result)
				assert_int(result.state.first_free).is_equal(1344)
				if baseline.is_empty():
					baseline = record.windows[0]
				assert_str(PracticeEvidence.compare(baseline, record.windows[0])).is_empty()
	var orders := [{"key": ["A", 1, 2], "orders": [WAIT]}]
	assert_dict(PracticeResolver.assemble(orders + orders)).is_equal({"A": [WAIT]})
	assert_dict(PracticeResolver.assemble(orders + [{"key": ["A", 1, 2], "orders": []}])).is_empty()


func test_rejected_and_corrupt_evidence_reports() -> void:
	var record := _capture()
	var sim := PracticeResolver.new(Practice.wave(true), {}, record)
	var first := S.play(sim, [{"kind": "step", "direction": Vector2i.DOWN}])
	assert_bool(first.valid).is_true()
	S.play(sim, [WAIT])
	assert_dict(record.windows[1].view).is_equal(first.state)
	assert_str(PracticeEvidence.replay(record.path)).is_empty()
	var file := record.path + "/window-1.json"
	var window := RecordCodec.read(file)
	var changed := window.duplicate(true)
	changed.chart.actions[0] = {"kind": "unknown"}
	assert_bool(RecordCodec.write(file, changed, true)).is_true()
	assert_str(PracticeEvidence.replay(record.path)).contains("Rejected input window 1")
	assert_bool(RecordCodec.write(file, {}, true)).is_true()
	assert_str(PracticeEvidence.replay(record.path)).contains("malformed window 1")
	var malformed := record.header.duplicate(true)
	malformed.initial.tick = 0.0
	malformed.check = RecordCodec.digest(
		[malformed.initial, malformed.phases, malformed.allocation]
	)
	assert_str(PracticeEvidence.incompatible(malformed)).contains("tick")


func test_matched_permutations_have_one_baseline_each() -> void:
	for layout in PracticeTrial.ROOMS.values():
		var state: Dictionary = Practice.comparison(layout, Practice.DEX).state
		var known := PracticeWitness.pilot(PracticeResolver.new(state).snapshot())
		var orders := PracticePilot.choose(known, [], "intercept")
		var baseline := {}
		for permutation in 8:
			var record := PracticeEvidence.new()
			var initial := state if not (permutation & 1) else S.reverse_rank(state)
			var sim := PracticeResolver.new(initial, {}, record, bool(permutation & 2))
			var view := sim.snapshot()
			var chart := Practice.chart(view, orders)
			var result := sim.resolve(view, chart)
			assert_bool(result.valid).is_true()
			if permutation & 4:
				assert_dict(sim.resolve(view, chart)).is_equal(result)
			assert_int(record.count).is_equal(1)
			if permutation == 0:
				baseline = record.windows.front()
			assert_str(PracticeEvidence.compare(baseline, record.windows.front())).is_empty()
