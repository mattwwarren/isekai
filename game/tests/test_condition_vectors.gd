extends GdUnitTestSuite

## The game's Condition evaluator held to the golden vectors in
## `contract/fixtures/condition_vectors/01_vectors.json` (RFC 0012 B7). The
## oracle runs `motifs/conditions.py` over the same file in
## `test_condition_vectors.py`, so a change to either evaluator the other does
## not share fails here or there rather than drifting (D-SPLIT). Each vector's
## ctx is flat; this side splits it with `ContractFixtures.split_ctx`, world
## fields to the world and everything else to the event ctx, because a world
## leaf here reads only the world. Read from the dev tree:
## `scripts/sync-game-contract.sh` does not bundle the directory.

const PLACEMENT_BOTH := "both"
const RETUNE := "retune: regenerate contract/fixtures/condition_vectors/01_vectors.json"


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func _cases() -> Array:
	var doc: Dictionary = ContractFixtures.condition_vectors(self)
	assert_bool(doc.has("_reason")).is_false()
	assert_dict(doc).is_equal(ContractLoader.strip_underscore_keys(doc))
	var cases: Array = doc.get("cases", [])
	assert_array(cases).is_not_empty()
	return cases


## Every `{field, op, value}` leaf of a condition tree, at any depth.
func _leaves(condition: Variant) -> Array:
	if typeof(condition) != TYPE_DICTIONARY:
		return []
	var tree: Dictionary = condition
	if tree.has("all") or tree.has("any"):
		var found: Array = []
		for branch: Variant in tree.get("all", tree.get("any")):
			found.append_array(_leaves(branch))
		return found
	if tree.has("not"):
		return _leaves(tree["not"])
	return [tree]


func _is_leaf(condition: Dictionary) -> bool:
	return condition.has("field")


func _evaluate(row: Dictionary) -> bool:
	var split := ContractFixtures.split_ctx(row["ctx"])
	return MotifMatcher.evaluate_condition(row["condition"], split["event"], split["world"])


## A missing or stray file fails here rather than shrinking the suite, and a
## fallback to the bundled `res://contract`, which has no such directory, fails
## loudly.
func test_the_directory_holds_exactly_the_one_file() -> void:
	ContractFixtures.assert_vectors_dir_holds_only(
		self,
		ContractFixtures.CONDITION_VECTORS_DIR,
		ContractFixtures.CONDITION_VECTORS_FILE,
		RETUNE
	)


func test_every_case_is_the_game_verdict() -> void:
	for row: Dictionary in _cases():
		(
			assert_bool(_evaluate(row))
			. override_failure_message("%s should be %s" % [row["id"], row["expect"]])
			. is_equal(row["expect"])
		)


## A `both` case is judged in each placement; a `when` case in an effect's and
## an aura's `when`; a `where` case in a motif's `where`.
func test_every_case_is_legal_in_its_placement() -> void:
	for row: Dictionary in _cases():
		var placement: String = row["placement"]
		var condition: Dictionary = row["condition"]
		var verdicts: Array = []
		if placement in [ContractConditionChecks.PLACEMENT_WHEN, PLACEMENT_BOTH]:
			verdicts.append(
				ContractLoader.validate(
					"effect", ContractFixtures.effect_with_when(self, condition)
				)
			)
			verdicts.append(
				ContractLoader.validate("effect", ContractFixtures.aura_with_when(self, condition))
			)
		if placement in [ContractConditionChecks.PLACEMENT_WHERE, PLACEMENT_BOTH]:
			verdicts.append(
				ContractLoader.validate("motif", ContractFixtures.motif_with_where(condition))
			)
		(
			assert_array(verdicts)
			. override_failure_message("%s has no placement" % row["id"])
			. is_not_empty()
		)
		for errors: Array in verdicts:
			assert_array(errors).override_failure_message("%s: %s" % [row["id"], errors]).is_empty()


func test_the_placement_is_the_one_its_leaves_force() -> void:
	for row: Dictionary in _cases():
		var expected := PLACEMENT_BOTH
		for leaf: Dictionary in _leaves(row["condition"]):
			if leaf["field"] in ContractConditionChecks.world_fields():
				expected = ContractConditionChecks.PLACEMENT_WHEN
			elif leaf["field"] in ContractConditionChecks.resolution_fields():
				expected = ContractConditionChecks.PLACEMENT_WHERE
		assert_str(row["placement"]).override_failure_message(row["id"]).is_equal(expected)


## Coverage is read off the rule table, not restated: every field holds eq, ne
## and in, and an ordered field the four orderings too.
func test_every_field_is_covered_under_every_op_it_holds() -> void:
	var seen := {}
	for row: Dictionary in _cases():
		for leaf: Dictionary in _leaves(row["condition"]):
			var ops: Dictionary = seen.get_or_add(leaf["field"], {})
			ops[leaf["op"]] = true
	for field: String in ContractConditionChecks.FIELD_RULES:
		var held: Array = ["eq", "ne", "in"]
		if ContractConditionChecks.FIELD_RULES[field]["ordered"]:
			held.append_array(ContractConditionChecks.ORDERING_OPS)
		held.sort()
		var covered: Array = (seen.get(field, {}) as Dictionary).keys()
		covered.sort()
		assert_array(covered).override_failure_message(field).is_equal(held)


func test_every_field_has_a_true_and_a_false_leaf_case() -> void:
	var verdicts := {}
	for row: Dictionary in _cases():
		if _is_leaf(row["condition"]):
			var seen: Dictionary = verdicts.get_or_add(row["condition"]["field"], {})
			seen[row["expect"]] = true
	for field: String in ContractConditionChecks.FIELD_RULES:
		(
			assert_bool((verdicts.get(field, {}) as Dictionary).has_all([true, false]))
			. override_failure_message(field)
			. is_true()
		)


## An absent world datum (no terrain under the body, say) is a silent false under
## every op, and `not` stays plain negation over it.
func test_an_absent_world_datum_is_false_under_every_op() -> void:
	var ops := {}
	for row: Dictionary in _cases():
		var condition: Dictionary = row["condition"]
		var world: Dictionary = ContractFixtures.split_ctx(row["ctx"])["world"]
		if (
			not _is_leaf(condition)
			or not condition["field"] in ContractConditionChecks.world_fields()
		):
			continue
		if not world.is_empty():
			continue
		ops[condition["op"]] = true
		assert_bool(_evaluate(row)).override_failure_message(row["id"]).is_false()
	var covered: Array = ops.keys()
	covered.sort()
	var every_op: Array = ContractLoader.condition_ops().duplicate()
	every_op.sort()
	assert_array(covered).is_equal(every_op)


func test_ne_and_not_eq_differ_on_an_absent_world_datum() -> void:
	var cases := _cases()
	var ids: Array = cases.map(func(row: Dictionary) -> String: return row["id"])
	var ne_index := ids.find("absent_world_ne_is_false")
	var not_eq_index := ids.find("absent_world_not_eq_is_true")
	assert_int(ne_index).is_greater_equal(0)
	assert_int(not_eq_index).is_equal(ne_index + 1)
	var ne: Dictionary = cases[ne_index]
	var not_eq: Dictionary = cases[not_eq_index]
	assert_dict(ne["condition"]).is_equal({"field": "terrain", "op": "ne", "value": "heat"})
	assert_dict(not_eq["condition"]).is_equal(
		{"not": {"field": "terrain", "op": "eq", "value": "heat"}}
	)
	assert_dict(ne["ctx"]).is_equal(not_eq["ctx"])
	assert_bool((ne["ctx"] as Dictionary).has("terrain")).is_false()
	assert_bool(_evaluate(ne)).is_false()
	assert_bool(_evaluate(not_eq)).is_true()


## The partition is a game-runtime API, pinned here on purpose: the oracle
## reads one flat mapping. A world leaf never reads the event ctx, even when
## that ctx carries a key of the same name, and an event leaf never reads the
## world.
func test_a_world_leaf_reads_only_the_world() -> void:
	var checked := 0
	for row: Dictionary in _cases():
		var condition: Dictionary = row["condition"]
		if not _is_leaf(condition) or not row["expect"]:
			continue
		var flat: Dictionary = row["ctx"]
		if condition["field"] in ContractConditionChecks.world_fields():
			checked += 1
			(
				assert_bool(MotifMatcher.evaluate_condition(condition, flat, {}))
				. override_failure_message("%s read the event ctx" % row["id"])
				. is_false()
			)
			(
				assert_bool(MotifMatcher.evaluate_condition(condition, {}, flat))
				. override_failure_message(row["id"])
				. is_true()
			)
	assert_int(checked).is_greater(0)


func test_an_event_leaf_reads_only_the_event_ctx() -> void:
	var checked := 0
	for row: Dictionary in _cases():
		var condition: Dictionary = row["condition"]
		if not _is_leaf(condition) or not row["expect"]:
			continue
		if condition["field"] in ContractConditionChecks.world_fields():
			continue
		var flat: Dictionary = row["ctx"]
		checked += 1
		(
			assert_bool(MotifMatcher.evaluate_condition(condition, {}, flat))
			. override_failure_message("%s read the world" % row["id"])
			. is_false()
		)
	assert_int(checked).is_greater(0)
