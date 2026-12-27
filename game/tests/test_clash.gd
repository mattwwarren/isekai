extends GdUnitTestSuite

## The clash odds and the seeded draw (RFC 0020 S1; D-CLASH and D-ODDS).
## `clash_vectors.json` was recorded from a Godot run that did not call `Clash`, so it
## can disagree with the module.

const VECTORS := "res://tests/fixtures/clash_vectors.json"
const DRAWS_PER_VECTOR := 16
const DEFAULT_ROW := [0.05, 0.05, 0.05]
## The operator-approved chances between equals, as [dodge, block, counter]. A
## retune edits this, `Clash.BASE_RATES` and the recorded vectors together.
const APPROVED := {
	"husk": [0.03, 0.05, 0.07],
	"pikeman": [0.03, 0.08, 0.04],
	"censer-bearer": [0.04, 0.07, 0.04],
	"kennel-hound": [0.08, 0.02, 0.05],
	"stitched-choir": [0.07, 0.03, 0.05],
	"lamp-thief": [0.09, 0.02, 0.04],
	"the-bravest": [0.09, 0.09, 0.12],
	"the-warden": [0.08, 0.22, 0.15],
	"the-choirmaster": [0.20, 0.10, 0.15],
	"the-first-descender": [0.13, 0.12, 0.20],
	"the-kennel-master": [0.22, 0.08, 0.15],
	"": DEFAULT_ROW,
}
## A rare or unique ordinary body's row (D-ODDS): the leading reaction doubled and
## the others as they are, or the row unchanged where none leads.
const APPROVED_RARE := {
	"husk": [0.03, 0.05, 0.14],
	"pikeman": [0.03, 0.16, 0.04],
	"censer-bearer": [0.04, 0.14, 0.04],
	"kennel-hound": [0.16, 0.02, 0.05],
	"stitched-choir": [0.14, 0.03, 0.05],
	"lamp-thief": [0.18, 0.02, 0.04],
	"": DEFAULT_ROW,
	"nobody": DEFAULT_ROW,
}
const RARE_RANKS := ["rare", "unique"]

var _striker: PlayerActor
var _target: EnemySquare


func before_test() -> void:
	_striker = auto_free(TestSupport.make_player())
	add_child(_striker)
	_target = auto_free(TestSupport.make_enemy())
	add_child(_target)


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_equal_attributes_give_each_reaction_its_base_rate() -> void:
	assert_array(Clash.REACTIONS).is_equal(["dodge", "block", "counter"])
	assert_int(Clash.BASE_RATES.size()).is_equal(APPROVED.size() - 1)
	for archetype: String in APPROVED:
		for value: float in [0.0, 37.5, 50.0, 100.0]:
			ClashSupport.set_target(_target, value, value, value)
			ClashSupport.set_striker(_striker, value, value)
			var odds := Clash.chances(archetype, _target, _striker)
			for index: int in Clash.REACTIONS.size():
				(
					assert_float(float(odds[Clash.REACTIONS[index]]))
					. override_failure_message(
						"%s %s at %s: %s" % [archetype, Clash.REACTIONS[index], value, odds]
					)
					. is_equal(float(APPROVED[archetype][index]))
				)


func test_a_stronger_target_never_has_a_lower_chance() -> void:
	var falls: Array[String] = []
	for archetype: String in APPROVED:
		for striker: int in range(0, 101, 5):
			ClashSupport.set_striker(_striker, striker, striker)
			var previous := {}
			for target: int in range(0, 101):
				ClashSupport.set_target(_target, target, target, target)
				var odds := Clash.chances(archetype, _target, _striker)
				for reaction: String in Clash.REACTIONS:
					if float(odds[reaction]) < float(previous.get(reaction, 0.0)):
						falls.append("%s %s %d vs %d" % [archetype, reaction, target, striker])
				previous = odds
	assert_array(falls).is_empty()

	for archetype: String in APPROVED:
		ClashSupport.set_striker(_striker, 50, 50)
		ClashSupport.set_target(_target, 40, 40, 40)
		var weaker := Clash.chances(archetype, _target, _striker)
		ClashSupport.set_target(_target, 60, 60, 60)
		var stronger := Clash.chances(archetype, _target, _striker)
		for reaction: String in Clash.REACTIONS:
			assert_float(float(stronger[reaction])).is_greater(float(weaker[reaction]))


func test_each_reaction_reads_its_own_pair() -> void:
	assert_array(_moved_by(_target, "dex")).is_equal([Clash.DODGE])
	assert_array(_moved_by(_target, "con")).is_equal([Clash.BLOCK])
	assert_array(_moved_by(_target, "str")).is_equal([Clash.COUNTER])
	assert_array(_moved_by(_striker, "dex")).is_equal([Clash.DODGE, Clash.COUNTER])
	assert_array(_moved_by(_striker, "str")).is_equal([Clash.BLOCK])


func test_a_timed_modifier_moves_the_odds() -> void:
	ClashSupport.set_target(_target, 50, 50, 50)
	ClashSupport.set_striker(_striker, 50, 50)
	var before := Clash.chances("husk", _target, _striker)

	_target.stat_modifiers = [_modifier("dex", 10.0)]
	var during := Clash.chances("husk", _target, _striker)
	assert_float(float(during[Clash.DODGE])).is_greater(float(before[Clash.DODGE]))

	_target.stat_modifiers = []
	assert_dict(Clash.chances("husk", _target, _striker)).is_equal(before)

	_striker.stat_modifiers = [_modifier("dex", 10.0)]
	var against := Clash.chances("husk", _target, _striker)
	assert_float(float(against[Clash.DODGE])).is_less(float(before[Clash.DODGE]))


## The bound that keeps the chances from summing past one: twice the gap is at
## most 2, so a row held to a half never needs normalising.
func test_no_row_sums_past_a_half_between_equals() -> void:
	var rows: Array = Clash.BASE_RATES.values()
	rows.append(Clash.DEFAULT_BASE_RATES)
	for row: Dictionary in rows:
		var total := 0.0
		for reaction: String in Clash.REACTIONS:
			assert_float(float(row[reaction])).is_greater_equal(0.0)
			total += float(row[reaction])
		assert_float(total).override_failure_message(str(row)).is_less_equal(0.5)


func test_the_chances_never_sum_past_one() -> void:
	var grid := [0, 25, 50, 75, 100]
	var offenders: Array[String] = []
	for archetype: String in APPROVED:
		for dex: int in grid:
			for con: int in grid:
				for strength: int in grid:
					ClashSupport.set_target(_target, dex, con, strength)
					for striker_dex: int in grid:
						for striker_str: int in grid:
							ClashSupport.set_striker(_striker, striker_dex, striker_str)
							_check_sum(archetype, offenders)
		# The debug loadout's value, past the attribute span.
		ClashSupport.set_target(_target, 200, 200, 200)
		ClashSupport.set_striker(_striker, 0, 0)
		_check_sum(archetype, offenders)
	assert_array(offenders).is_empty()


func test_the_ceiling_holds_one_chance_below_certainty() -> void:
	assert_float(Clash.CEILING).is_equal(0.9)
	assert_float(Clash.chance(0.5, 100.0, 0.0)).is_equal(Clash.CEILING)


func test_a_negative_or_non_finite_base_rate_never_reacts() -> void:
	assert_float(Clash.chance(-0.1, 50.0, 50.0)).is_equal(0.0)
	for base_rate: float in [NAN, INF]:
		var answer := [-1.0]
		await (
			assert_error(func() -> void: answer[0] = Clash.chance(base_rate, 50.0, 50.0))
			. is_push_error("clash: chance needs a finite base rate, got %s" % base_rate)
		)
		assert_float(float(answer[0])).is_equal(0.0)


func test_a_non_finite_attribute_reads_as_equals() -> void:
	var answer := [-1.0]
	await (
		assert_error(func() -> void: answer[0] = Clash.chance(0.2, NAN, 50.0))
		. is_push_error(
			"gap_curve: gap needs finite attributes, got actor=%s opposition=%s" % [NAN, 50.0]
		)
	)
	assert_float(float(answer[0])).is_equal(0.2)


func test_every_generated_archetype_has_its_own_row() -> void:
	var archetypes: Array = (
		LocalFloorGenerator.HOSTILE_ARCHETYPES + LocalFloorGenerator.BOSS_ARCHETYPES
	)
	archetypes.append(ContractVocabulary.BRAVEST_ARCHETYPE)
	assert_array(Clash.BASE_RATES.keys()).contains_exactly_in_any_order(archetypes)


func test_an_unnamed_archetype_takes_the_default_and_rows_are_copies() -> void:
	for archetype: String in ["", "npc", "nobody"]:
		assert_dict(Clash.base_rates(archetype)).is_equal(Clash.DEFAULT_BASE_RATES)
	for archetype: String in ["husk", "nobody"]:
		var row := Clash.base_rates(archetype)
		var original := row.duplicate()
		assert_bool(row.is_read_only()).is_false()
		row[Clash.DODGE] = 1.0
		assert_dict(Clash.base_rates(archetype)).is_equal(original)


func test_a_rare_or_unique_ordinary_body_leans_harder() -> void:
	var ordinary: Array = LocalFloorGenerator.HOSTILE_ARCHETYPES + ["", "nobody"]
	assert_array(APPROVED_RARE.keys()).contains_exactly_in_any_order(ordinary)
	for archetype: String in APPROVED_RARE:
		for rank: String in RARE_RANKS:
			var row := Clash.base_rates(archetype, rank)
			_assert_row(row, APPROVED_RARE[archetype], "%s %s" % [archetype, rank])
			var total := 0.0
			for reaction: String in Clash.REACTIONS:
				total += float(row[reaction])
			assert_float(total).is_less_equal(0.5)


func test_a_flat_row_has_no_lean_to_raise() -> void:
	for rank: String in RARE_RANKS:
		assert_dict(Clash.base_rates("nobody", rank)).is_equal(Clash.DEFAULT_BASE_RATES)


func test_only_an_ordinary_rare_or_unique_moves_a_row() -> void:
	for archetype: String in APPROVED:
		for rank: String in ["", "grunt", "heavy"]:
			assert_dict(Clash.base_rates(archetype, rank)).is_equal(Clash.base_rates(archetype))
	var special: Array = (
		LocalFloorGenerator.BOSS_ARCHETYPES + [ContractVocabulary.BRAVEST_ARCHETYPE]
	)
	assert_array(special).has_size(5)
	for archetype: String in special:
		for rank: String in RARE_RANKS:
			assert_dict(Clash.base_rates(archetype, rank)).is_equal(Clash.BASE_RATES[archetype])


## The draw and `ClashSupport.seed_for` both ask `chances`, which reads the rank off
## the body.
func test_the_odds_read_the_targets_rank() -> void:
	ClashSupport.set_target(_target, 50, 50, 50)
	ClashSupport.set_striker(_striker, 50, 50)
	for rank: String in RARE_RANKS:
		_target.rank = rank
		_assert_row(Clash.chances("husk", _target, _striker), APPROVED_RARE["husk"], rank)
	_target.rank = "heavy"
	_assert_row(Clash.chances("husk", _target, _striker), APPROVED["husk"], "heavy")
	# A body that is no `EnemySquare` has no rank to read.
	_assert_row(Clash.chances("", _striker, _striker), DEFAULT_ROW, "no rank")


func test_a_husk_reacts_less_than_any_boss() -> void:
	var husk := Clash.base_rates("husk")
	for boss: String in LocalFloorGenerator.BOSS_ARCHETYPES:
		var row := Clash.base_rates(boss)
		for reaction: String in Clash.REACTIONS:
			(
				assert_float(float(husk[reaction]))
				. override_failure_message("%s %s" % [boss, reaction])
				. is_less(float(row[reaction]))
			)


## What observe names over a body (RFC 0020 B4): the reaction with the highest base
## rate, and nothing where the three are equal.
func test_a_body_leans_to_its_highest_base_rate() -> void:
	assert_str(Clash.lean_of("husk")).is_equal(Clash.COUNTER)
	assert_str(Clash.lean_of("pikeman")).is_equal(Clash.BLOCK)
	assert_str(Clash.lean_of("kennel-hound")).is_equal(Clash.DODGE)
	assert_str(Clash.lean_of("the-warden")).is_equal(Clash.BLOCK)
	for archetype: String in ["", "npc", "nobody"]:
		assert_str(Clash.lean_of(archetype)).override_failure_message(archetype).is_empty()


## No row ties today, so a retune that makes one is asked of the rule itself.
func test_a_tie_for_the_highest_rate_goes_to_the_first_in_draw_order() -> void:
	var tied_low := {Clash.DODGE: 0.02, Clash.BLOCK: 0.08, Clash.COUNTER: 0.08}
	assert_str(Clash.leading_reaction(tied_low)).is_equal(Clash.BLOCK)
	var tied_high := {Clash.DODGE: 0.08, Clash.BLOCK: 0.02, Clash.COUNTER: 0.08}
	assert_str(Clash.leading_reaction(tied_high)).is_equal(Clash.DODGE)
	var equal := {Clash.DODGE: 0.3, Clash.BLOCK: 0.1 + 0.2, Clash.COUNTER: 0.3}
	assert_str(Clash.leading_reaction(equal)).is_empty()


## A mark crosses the wire as an index, so the order is part of the replay.
func test_the_marks_are_the_reactions_then_the_rungs() -> void:
	assert_array(Clash.MARKS).is_equal(Clash.REACTIONS + Clash.RUNGS)


## Binary-exact odds, so each boundary sample is exact: a sample on a boundary
## belongs to the next outcome.
func test_one_sample_is_picked_in_dodge_block_counter_order() -> void:
	var odds := {Clash.DODGE: 0.25, Clash.BLOCK: 0.25, Clash.COUNTER: 0.125, Clash.NONE: 0.375}
	assert_str(Clash.pick(odds, 0.0)).is_equal("dodge")
	assert_str(Clash.pick(odds, 0.25)).is_equal("block")
	assert_str(Clash.pick(odds, 0.5)).is_equal("counter")
	assert_str(Clash.pick(odds, 0.625)).is_equal("none")
	assert_str(Clash.pick(odds, 1.0)).is_equal("none")
	assert_str(Clash.pick(_zero_odds(), 0.0)).is_equal("none")
	# A reaction the odds do not name has no chance.
	assert_str(Clash.pick({}, 0.0)).is_equal("none")
	assert_str(Clash.pick({Clash.COUNTER: 0.5}, 0.25)).is_equal("counter")


## The stream position never depends on the odds, so a retune or a body with no
## chance to react cannot shift a later draw.
func test_a_draw_consumes_exactly_one_sample() -> void:
	for odds: Dictionary in [
		_zero_odds(),
		Clash.base_rates("the-warden"),
		Clash.base_rates("husk", "rare"),
		{Clash.DODGE: 0.9},
	]:
		var rng := RandomNumberGenerator.new()
		rng.seed = 1215
		var probe := RandomNumberGenerator.new()
		probe.seed = 1215
		Clash.draw(odds, rng)
		probe.randf()
		assert_int(rng.state).is_equal(probe.state)


func test_the_recorded_vectors_reproduce() -> void:
	var doc: Variant = ContractLoader.read_json(VECTORS)
	assert_bool(doc is Dictionary).is_true()
	if not doc is Dictionary:
		return
	var tolerance := float(doc["tolerance"])
	assert_float(tolerance).is_greater(0.0)
	var rows: Array = doc["vectors"]
	assert_array(rows).is_not_empty()
	var seen := {}
	for index: int in rows.size():
		var row: Dictionary = rows[index]
		_target.attributes = row["target"]
		_striker.attributes = row["striker"]
		var odds := Clash.chances(str(row["archetype"]), _target, _striker)
		var expected: Dictionary = row["chances"]
		assert_array(odds.keys()).contains_exactly_in_any_order(expected.keys())
		for outcome: String in expected:
			(
				assert_float(float(odds[outcome]))
				. override_failure_message("vector %d %s: %s" % [index, outcome, odds])
				. is_equal_approx(float(expected[outcome]), tolerance)
			)
		var draws: Array = row["draws"]
		assert_int(draws.size()).is_equal(DRAWS_PER_VECTOR)
		var label := "vector %d" % index
		assert_array(_draws(odds, int(row["seed"]))).override_failure_message(label).is_equal(draws)
		# A second generator on the same seed replays the same reactions (D-WALL).
		assert_array(_draws(odds, int(row["seed"]))).override_failure_message(label).is_equal(draws)
		for outcome: String in draws:
			seen[outcome] = true
	assert_array(seen.keys()).contains_exactly_in_any_order(["dodge", "block", "counter", "none"])


## The reactions whose chance changes when only `key` on `actor` moves.
func _assert_row(rates: Dictionary, expected: Array, label: String) -> void:
	for index: int in Clash.REACTIONS.size():
		(
			assert_float(float(rates[Clash.REACTIONS[index]]))
			. override_failure_message("%s: %s" % [label, rates])
			. is_equal_approx(float(expected[index]), 1.0e-9)
		)


func _moved_by(actor: Actor, key: String) -> Array[String]:
	ClashSupport.set_target(_target, 50, 50, 50)
	ClashSupport.set_striker(_striker, 50, 50)
	var before := Clash.chances("husk", _target, _striker)
	actor.attributes = ActorAttributes.with_value(actor.attributes, key, 70.0)
	var after := Clash.chances("husk", _target, _striker)
	var moved: Array[String] = []
	for reaction: String in Clash.REACTIONS:
		if after[reaction] != before[reaction]:
			moved.append(reaction)
	return moved


func _check_sum(archetype: String, offenders: Array[String]) -> void:
	var odds := Clash.chances(archetype, _target, _striker)
	var reacts := 0.0
	for reaction: String in Clash.REACTIONS:
		reacts += float(odds[reaction])
	var none := float(odds[Clash.NONE])
	if reacts > 1.0 or none < 0.0 or absf(reacts + none - 1.0) > 1e-9:
		offenders.append("%s %s: %s" % [archetype, _target.attributes, odds])


func _draws(odds: Dictionary, run_seed: int) -> Array[String]:
	var rng := RandomNumberGenerator.new()
	rng.seed = run_seed
	var names: Array[String] = []
	for index: int in DRAWS_PER_VECTOR:
		names.append(Clash.draw(odds, rng))
	return names


func _zero_odds() -> Dictionary:
	return {Clash.DODGE: 0.0, Clash.BLOCK: 0.0, Clash.COUNTER: 0.0}


## One live timed entry on `attr.<key>`, as `StatModifiers.apply` stores it.
func _modifier(key: String, delta: float) -> Dictionary:
	return {
		"skill": "skill:x", "effect": 0, "target": "attr.%s" % key, "delta": delta, "until_turn": 9
	}
