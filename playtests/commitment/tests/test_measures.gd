extends GdUnitTestSuite

const S := preload("res://commitment/tests/commitment_support.gd")
const WAIT := {"kind": "wait"}


func _measure(state: Dictionary, actions: Array, phases := {}) -> Dictionary:
	var record := PracticeEvidence.new()
	var result := S.play(PracticeResolver.new(state, phases, record), actions)
	assert_bool(result.valid).is_true()
	return record.measures.actors.you


func test_stationary_slots_misses_and_exposure() -> void:
	for fast in [false, true]:
		var orders := ["B", "A", "D", "C"] if fast else ["B", "A"]
		var m := _measure(Practice.snapshot(fast), orders)
		assert_array(m.impacts).is_equal([140, 490, 840, 1190] if fast else [280, 980])
		assert_int(m.starts).is_equal(orders.size())
		assert_int(m.cycles).is_equal(orders.size())
		assert_float(m.spent).is_equal(orders.size() * 15.0)
		assert_int(m.exposure).is_equal(1190 if fast else 1400)
		assert_array(m.contacts).is_equal(orders)
		assert_int(m.defeats).is_equal(orders.size())
	var repeat := _measure(Practice.snapshot(), ["B", "B"])
	assert_int(repeat.misses).is_equal(1)
	assert_int(repeat.hits).is_equal(1)
	assert_float(repeat.spent).is_equal(30.0)
	assert_float(repeat.refill).is_equal_approx(8.4, 0.001)
	var single := _measure(Practice.snapshot(), ["A"])
	assert_int(single.first_free).is_equal(700)
	var solo := _measure(
		Practice.comparison(Practice.SOLO, Practice.STARTER).state, [S.strike("A")]
	)
	assert_int(solo.exposure).is_equal(280)
	assert_int(solo.last_kill).is_equal(280)
	assert_int(solo.first_free).is_equal(700)


func test_interception_and_broken_route() -> void:
	for layout in [Practice.APPROACH, Practice.LATE]:
		var m := _measure(Practice.active(layout, true), ["A", "B", "D", "C"].map(S.strike))
		assert_int(m.misses).is_equal(1 if layout == Practice.LATE else 0)
		assert_int(m.contacts.size()).is_equal(3 if layout == Practice.LATE else 4)
	for condition in ["always", "reached"]:
		var m := _measure(Practice.active(Practice.BROKEN, true), S.route(condition))
		assert_int(m.skips).is_equal(1 if condition == "reached" else 0)
		assert_float(m.distance).is_zero()
		assert_float(m.spent).is_equal(15.0 if condition == "reached" else 30.0)


func test_recovery_crosses_window() -> void:
	var record := PracticeEvidence.new()
	var sim := PracticeResolver.new(Practice.active(Practice.APPROACH, true), {}, record)
	S.play(sim, [WAIT, WAIT, WAIT, WAIT, S.strike("A")])
	var first: Dictionary = record.measures.actors.you
	assert_array(first.impacts).is_equal([1260])
	assert_int(first.cycles).is_zero()
	assert_int(first.outstanding).is_equal(70)
	S.play(sim, [WAIT])
	assert_int(first.cycles).is_equal(1)
	assert_int(record.windows[1].measures.you.locked).is_equal(70)
	assert_array(record.windows[1].measures.you.launches).is_equal([1470])
	assert_int(record.windows[0].measures.you.cycles).is_zero()

	var balanced := Practice.comparison(Practice.REVISION, Practice.BALANCED)
	var stationary := PracticeEvidence.new()
	var room := PracticeResolver.new(balanced.state, {}, stationary)
	assert_bool(S.play(room, ["B", "A", "D"]).valid).is_true()
	var opening: Dictionary = stationary.windows[0].measures.you
	assert_int(opening.cycles).is_equal(2)
	assert_int(opening.ready).is_equal(1647)
	assert_int(opening.outstanding).is_equal(247)
	assert_bool(opening.has("first_free")).is_false()
	assert_bool(stationary.measures.actors.you.has("first_free")).is_false()
	assert_bool(S.play(room, ["C"]).valid).is_true()
	var next: Dictionary = stationary.windows[1].measures.you
	assert_int(next.locked).is_equal(247)
	assert_array(next.launches).is_equal([1647])
	assert_int(next.outstanding).is_zero()
	assert_int(next.first_free).is_equal(2196)
	assert_int(stationary.measures.actors.you.first_free).is_equal(2196)


func test_easy_pushed_and_interrupted() -> void:
	for pushed in [false, true]:
		var orders := S.burst("DEFC") if pushed else ["D", "E", "F", "C"].map(S.strike)
		var m := _measure(Practice.wave(true), orders)
		assert_int(m.cycles).is_equal(4)
		assert_float(m.spent).is_equal(80.0 if pushed else 60.0)
		assert_int(m.first_free).is_equal(1344 if pushed else 1400)
		assert_int(m.pushed).is_equal(4 if pushed else 0)
	var record := PracticeEvidence.new()
	var sim := PracticeResolver.new(Practice.wave(true), {}, record)
	S.play(sim, S.burst("DEGCF"))
	S.play(sim, [WAIT])
	var actor: Dictionary = record.measures.actors.you
	assert_int(actor.deflected).is_equal(1)
	assert_int(actor.debt_ticks).is_equal(280)
	assert_int(actor.launches.back()).is_equal(2030)


func test_defense_distance_pass_and_pull() -> void:
	for mastery in [false, true]:
		var initial := Practice.active(Practice.CHARGE)
		initial.mastery = mastery
		var m := _measure(initial, [S.reserve()])
		assert_int(m.defenses).is_equal(1)
		assert_int(m.integrated).is_equal(int(mastery))
		assert_int(m.follows).is_equal(int(not mastery))
	var duel := Practice.active(Practice.DUEL)
	var dodge := _measure(duel, [S.dodge()], {"A": S.hold(duel.positions.A, 1399)})
	assert_int(dodge.ready).is_equal(1819)
	assert_float(dodge.spent).is_equal(22.0)
	for fast in [false, true]:
		var pass_order := {"kind": "step", "direction": Vector2i.RIGHT, "pass": true}
		var m := _measure(Practice.active(Practice.GAP, fast), [pass_order])
		assert_float(m.distance).is_equal(64.0 if fast else 16.0)
	for layout in Practice.CROSSINGS:
		var m := _measure(Practice.active(layout), [S.strike("A").merged({"pull": true})])
		assert_int(m.pulled).is_equal(int(layout == Practice.EARLY))
		assert_float(m.spent).is_equal(15.0)


func test_shortfall_and_failed_record_are_not_success() -> void:
	var state := Practice.wave()
	state.body = 0.0
	var m := _measure(state, [S.strike("E")])
	assert_int(m.shortfalls).is_equal(1)
	assert_float(m.spent).is_zero()
	assert_bool(m.has("last_kill")).is_false()
	var root := RecordCodec.session(true)
	assert_bool(RecordCodec.write(root + "/file", {"a": 1})).is_true()
	var record := PracticeEvidence.new(root + "/file")
	assert_bool(S.play(PracticeResolver.new(state, {}, record), [WAIT]).valid).is_true()
	assert_bool(record.failed).is_true()
	assert_str(PracticeEvidence.replay(record.path)).is_not_empty()
