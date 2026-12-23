extends GdUnitTestSuite

# Typed conditions on the game side (RFC 0012 S3): a closed field set with one
# value type per field, in two placements. A motif's `where` admits the eleven
# event fields plus the seven resolution fields, `red`, `social_break`,
# `infused_type` and `streak` (RFC 0015 S3), `met_by`, `pressure` and `opening`
# (RFC 0020 S2); an effect's `when` admits the
# eleven plus the three world fields. `fallback` is a ctx field but no
# condition field, so it is unknown in both. `ContractConditionChecks` holds the field
# tables and the leaf check; this suite pins those tables to common.json and
# asserts the five distinct messages, the fifth a threshold on `hp_pct` that is
# not a percent (D-PCT, RFC 0013 S3). A suite of its own, following
# `test_contract_damage_type.gd`: the fixture-directory sweeps in
# `test_contract_skill.gd` already pick the new fixtures up by glob, so they are
# not repeated here.

const SIMPLE_WHERE := "effect.when"
const MOTIF_WHERE := "motif.pattern.where"
const RED_ROLL := {"deficit_pct": 12.5, "chance": 0.4, "success": true, "backlash_id": "surge:1"}
## One legal eq/ne value per field; `in` wraps it in an array.
const MATCHING := {
	"hp_pct": 30,
	"mana_pct": -10,
	"exhaustion": 5.5,
	"distance": 48,
	"enemies_in_range": 2,
	"ms_since_last_verb": 900,
	"telegraph_tier": 1,
	"floor": 3,
	"target_kind": "hostile",
	"last_verbs": ["dodge", null, "strike"],
	"target_will_pct": null,
	"red": RED_ROLL,
	"social_break": "yield",
	ContractConditionChecks.EVENT_CTX_INFUSED_TYPE_FIELD: "heat",
	ContractConditionChecks.EVENT_CTX_STREAK_FIELD: 2,
	ContractConditionChecks.EVENT_CTX_MET_BY_FIELD: "dodge",
	ContractConditionChecks.EVENT_CTX_PRESSURE_FIELD: 1.3,
	ContractConditionChecks.EVENT_CTX_OPENING_FIELD: true,
	"terrain": "heat",
	"last_damage_type": "shock",
	"opponents_in_reach": 2,
}
## One value per field that the field can never hold under `eq`.
const MISMATCHING := {
	"hp_pct": "low",
	"mana_pct": true,
	"exhaustion": null,
	"distance": [48],
	"enemies_in_range": "two",
	"ms_since_last_verb": false,
	"telegraph_tier": "1",
	"floor": {},
	"target_kind": "hostile-and-friendly",
	"last_verbs": ["dodge", "strike"],
	"target_will_pct": 150,
	"red": {"deficit_pct": 12.5, "chance": 0.4},
	"social_break": "shatter",
	ContractConditionChecks.EVENT_CTX_INFUSED_TYPE_FIELD: "magic",
	ContractConditionChecks.EVENT_CTX_STREAK_FIELD: "two",
	ContractConditionChecks.EVENT_CTX_MET_BY_FIELD: "parry",
	ContractConditionChecks.EVENT_CTX_PRESSURE_FIELD: "two",
	ContractConditionChecks.EVENT_CTX_OPENING_FIELD: false,
	"terrain": "magic",
	"last_damage_type": null,
	"opponents_in_reach": true,
}
const NUMBER_OPS := ["eq", "ne", "lt", "le", "gt", "ge"]
## Exactly 0 or at least 1, above 100 included (D-PCT, RFC 0013 S3).
const PCT_ACCEPTED := [0, 0.0, 1, 1.0, 12.5, 100, 150]
const PCT_MESSAGE := "value: expected a percent, 0 or a number of at least 1, for hp_pct"
const PCT_EFFECT_FIXTURES := [
	"28_when_hp_pct_fraction_lt.json",
	"29_when_hp_pct_fraction_in.json",
	"30_when_hp_pct_negative.json",
]


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_the_field_tables_mirror_the_schema_enums() -> void:
	for root: String in [ContractLoader.contract_dir(), ContractLoader.BUNDLED_CONTRACT_DIR]:
		var defs: Dictionary = ContractLoader.read_json("%s/schema/common.json" % root)["$defs"]
		assert_array(ContractConditionChecks.event_fields()).contains_exactly_in_any_order(
			defs["event_condition_field"]["enum"]
		)
		assert_array(ContractConditionChecks.resolution_fields()).contains_exactly_in_any_order(
			defs["resolution_condition_field"]["enum"]
		)
		assert_array(ContractConditionChecks.world_fields()).contains_exactly_in_any_order(
			defs["world_condition_field"]["enum"]
		)
	var tabled: Array = (
		ContractConditionChecks.event_fields()
		+ ContractConditionChecks.resolution_fields()
		+ ContractConditionChecks.world_fields()
	)
	assert_array(ContractConditionChecks.field_kinds().keys()).contains_exactly_in_any_order(tabled)
	assert_array(MATCHING.keys()).contains_exactly_in_any_order(tabled)


## The `where` set is every key an event's ctx can carry once the verb has
## resolved, which is why a `where` on a resolution field works today.
func test_the_where_fields_are_every_resolved_ctx_key() -> void:
	var ctx := (
		TestSupport
		. make_ctx(
			{
				"red": RED_ROLL,
				"social_break": "yield",
				ContractConditionChecks.EVENT_CTX_INFUSED_TYPE_FIELD: "heat",
				ContractConditionChecks.EVENT_CTX_STREAK_FIELD: 2,
				ContractConditionChecks.EVENT_CTX_MET_BY_FIELD: "counter",
				ContractConditionChecks.EVENT_CTX_PRESSURE_FIELD: 1.3,
				ContractConditionChecks.EVENT_CTX_OPENING_FIELD: true,
			}
		)
	)
	assert_array(ctx.keys()).contains_exactly_in_any_order(
		ContractConditionChecks.event_fields() + ContractConditionChecks.resolution_fields()
	)
	var event := TestSupport.make_event({ContractVocabulary.EVENT_CTX_FIELD: ctx})
	assert_array(ContractLoader.validate("event", event)).is_empty()


func test_a_matching_value_is_accepted_per_field_in_every_legal_placement() -> void:
	for field: String in MATCHING:
		var value: Variant = MATCHING[field]
		for leaf: Dictionary in [
			ContractFixtures.leaf(field, "eq", value), ContractFixtures.leaf(field, "in", [value])
		]:
			for errors: Array in _legal_verdicts(field, leaf):
				assert_array(errors).override_failure_message("%s: %s" % [leaf, errors]).is_empty()


func test_a_mismatching_value_is_refused_per_field() -> void:
	for field: String in MISMATCHING:
		var leaf := ContractFixtures.leaf(field, "eq", MISMATCHING[field])
		var kind: String = ContractConditionChecks.kind_for_field(field)
		var expected := (
			"value: expected %s for %s" % [ContractConditionChecks.KIND_LABELS[kind], field]
		)
		for errors: Array in _legal_verdicts(field, leaf):
			assert_int(errors.size()).override_failure_message(str(errors)).is_equal(1)
			if not errors.is_empty():
				assert_str(errors[0]).ends_with(expected)


func test_an_unknown_field_has_its_own_message() -> void:
	for field: Variant in [
		"mood",
		"attr.dex",
		"dex",
		"",
		"verb",
		"outcome",
		"actor_turn",
		ContractConditionChecks.EVENT_CTX_FALLBACK_FIELD,
		3,
	]:
		var leaf := ContractFixtures.leaf(field, "eq", 1)
		(
			assert_array(
				ContractLoader.validate("effect", ContractFixtures.effect_with_when(self, leaf))
			)
			. is_equal(["%s.field: %s is not a legal condition field" % [SIMPLE_WHERE, str(field)]])
		)
		(
			assert_array(ContractLoader.validate("motif", ContractFixtures.motif_with_where(leaf)))
			. is_equal(["%s.field: %s is not a legal condition field" % [MOTIF_WHERE, str(field)]])
		)


func test_an_op_the_field_does_not_hold_has_its_own_message() -> void:
	var leaf := ContractFixtures.leaf("target_kind", "lt", "hostile")
	(
		assert_array(
			ContractLoader.validate("effect", ContractFixtures.effect_with_when(self, leaf))
		)
		. is_equal(["%s.op: lt is not legal for target_kind" % SIMPLE_WHERE])
	)


func test_a_world_field_is_legal_under_when_only() -> void:
	for field: String in ContractConditionChecks.world_fields():
		var leaf := ContractFixtures.leaf(field, "eq", MATCHING[field])
		var nested := {"all": [ContractFixtures.leaf("hp_pct", "lt", 25), {"not": {"any": [leaf]}}]}
		(
			assert_array(
				ContractLoader.validate("effect", ContractFixtures.effect_with_when(self, nested))
			)
			. is_empty()
		)
		(
			assert_array(
				ContractLoader.validate("effect", ContractFixtures.aura_with_when(self, nested))
			)
			. is_empty()
		)
		(
			assert_array(
				ContractLoader.validate(
					"skill",
					TestSupport.make_skill(
						{"effects": [ContractFixtures.effect_with_when(self, leaf)]}
					)
				)
			)
			. is_empty()
		)
		(
			assert_array(ContractLoader.validate("motif", ContractFixtures.motif_with_where(leaf)))
			. is_equal(
				["%s.field: %s reads the world and is legal under when only" % [MOTIF_WHERE, field]]
			)
		)
		(
			assert_array(
				ContractLoader.validate("motif", ContractFixtures.motif_with_where(nested))
			)
			. is_equal(
				[
					(
						"%s.all[1].not.any[0].field: %s reads the world and is legal under when only"
						% [MOTIF_WHERE, field]
					)
				]
			)
		)


func test_a_resolution_field_is_legal_under_where_only() -> void:
	for field: String in ContractConditionChecks.resolution_fields():
		var leaf := ContractFixtures.leaf(field, "ne", MATCHING[field])
		var message := (
			"field: %s is known only after the verb resolves and is legal under where only" % field
		)
		(
			assert_array(ContractLoader.validate("motif", ContractFixtures.motif_with_where(leaf)))
			. is_empty()
		)
		(
			assert_array(
				ContractLoader.validate("effect", ContractFixtures.effect_with_when(self, leaf))
			)
			. is_equal(["%s.%s" % [SIMPLE_WHERE, message]])
		)
		(
			assert_array(
				ContractLoader.validate("effect", ContractFixtures.aura_with_when(self, leaf))
			)
			. is_equal(["%s.%s" % [SIMPLE_WHERE, message]])
		)
		var skill := TestSupport.make_skill(
			{"effects": [ContractFixtures.effect_with_when(self, {"not": leaf})]}
		)
		assert_array(ContractLoader.validate("skill", skill)).is_equal(
			["skill.effects[0].when.not.%s" % message]
		)


func test_a_bool_is_not_a_number() -> void:
	for op: String in ["eq", "lt"]:
		(
			assert_array(
				ContractLoader.validate(
					"effect",
					ContractFixtures.effect_with_when(
						self, ContractFixtures.leaf("hp_pct", op, true)
					)
				)
			)
			. is_equal(["%s.value: expected a number for hp_pct" % SIMPLE_WHERE])
		)


func test_target_will_pct_equality_is_bounded_and_ordering_is_not() -> void:
	(
		assert_array(
			ContractLoader.validate(
				"effect",
				ContractFixtures.effect_with_when(
					self, ContractFixtures.leaf("target_will_pct", "eq", 150)
				)
			)
		)
		. is_equal(
			["%s.value: expected a number from 0 to 100 or null for target_will_pct" % SIMPLE_WHERE]
		)
	)
	(
		assert_array(
			ContractLoader.validate(
				"effect",
				ContractFixtures.effect_with_when(
					self, ContractFixtures.leaf("target_will_pct", "lt", 150)
				)
			)
		)
		. is_empty()
	)
	(
		assert_array(
			ContractLoader.validate(
				"effect",
				ContractFixtures.effect_with_when(
					self, ContractFixtures.leaf("target_will_pct", "lt", null)
				)
			)
		)
		. is_equal(["%s.value: expected a number for target_will_pct" % SIMPLE_WHERE])
	)


func test_a_malformed_red_roll_is_refused() -> void:
	var extra: Dictionary = RED_ROLL.duplicate()
	extra["extra"] = 1
	var out_of_range: Dictionary = RED_ROLL.duplicate()
	out_of_range["chance"] = 2
	var empty_backlash: Dictionary = RED_ROLL.duplicate()
	empty_backlash["backlash_id"] = ""
	for value: Variant in [extra, out_of_range, empty_backlash, {"deficit_pct": 1}, true]:
		(
			assert_array(
				ContractLoader.validate(
					"motif",
					ContractFixtures.motif_with_where(ContractFixtures.leaf("red", "eq", value))
				)
			)
			. is_equal(["%s.value: expected a red roll or null for red" % MOTIF_WHERE])
		)


func test_a_scalar_in_is_refused() -> void:
	(
		assert_array(
			ContractLoader.validate(
				"effect",
				ContractFixtures.effect_with_when(
					self, ContractFixtures.leaf("target_kind", "in", "hostile")
				)
			)
		)
		. is_equal(
			[
				(
					"%s.value: expected an array whose items are each a target kind for target_kind"
					% SIMPLE_WHERE
				)
			]
		)
	)


## D-PCT (RFC 0013 S3): a threshold on `hp_pct` is exactly 0 or at least 1,
## under every op and as each `in` item; above 100 is legal.
func test_a_percent_threshold_is_accepted_per_op_and_as_in_items() -> void:
	for value: Variant in PCT_ACCEPTED:
		for op: String in NUMBER_OPS:
			var leaf := ContractFixtures.leaf("hp_pct", op, value)
			for errors: Array in _legal_verdicts("hp_pct", leaf):
				assert_array(errors).override_failure_message("%s: %s" % [leaf, errors]).is_empty()
	var listed := ContractFixtures.leaf("hp_pct", "in", PCT_ACCEPTED)
	for errors: Array in _legal_verdicts("hp_pct", listed):
		assert_array(errors).override_failure_message("%s: %s" % [listed, errors]).is_empty()


func test_a_fraction_or_a_negative_threshold_has_its_own_message() -> void:
	for leaf: Dictionary in [
		ContractFixtures.leaf("hp_pct", "lt", 0.5),
		ContractFixtures.leaf("hp_pct", "eq", 0.5),
		ContractFixtures.leaf("hp_pct", "in", [10, 0.25]),
		ContractFixtures.leaf("hp_pct", "ge", -5),
	]:
		(
			assert_array(
				ContractLoader.validate("effect", ContractFixtures.effect_with_when(self, leaf))
			)
			. is_equal(["%s.%s" % [SIMPLE_WHERE, PCT_MESSAGE]])
		)
		(
			assert_array(
				ContractLoader.validate("effect", ContractFixtures.aura_with_when(self, leaf))
			)
			. is_equal(["%s.%s" % [SIMPLE_WHERE, PCT_MESSAGE]])
		)
		(
			assert_array(ContractLoader.validate("motif", ContractFixtures.motif_with_where(leaf)))
			. is_equal(["%s.%s" % [MOTIF_WHERE, PCT_MESSAGE]])
		)


func test_a_nested_fraction_threshold_names_its_path() -> void:
	var bad := ContractFixtures.leaf("hp_pct", "lt", 0.5)
	var nested := {"all": [ContractFixtures.leaf("hp_pct", "lt", 25), {"not": bad}]}
	(
		assert_array(
			ContractLoader.validate("effect", ContractFixtures.effect_with_when(self, nested))
		)
		. is_equal(["%s.all[1].not.%s" % [SIMPLE_WHERE, PCT_MESSAGE]])
	)
	(
		assert_array(ContractLoader.validate("motif", ContractFixtures.motif_with_where(nested)))
		. is_equal(["%s.all[1].not.%s" % [MOTIF_WHERE, PCT_MESSAGE]])
	)


func test_a_threshold_that_is_not_a_number_is_still_a_type_failure() -> void:
	for leaf: Dictionary in [
		ContractFixtures.leaf("hp_pct", "lt", "low"), ContractFixtures.leaf("hp_pct", "eq", true)
	]:
		(
			assert_array(
				ContractLoader.validate("effect", ContractFixtures.effect_with_when(self, leaf))
			)
			. is_equal(["%s.value: expected a number for hp_pct" % SIMPLE_WHERE])
		)


func test_the_percent_rule_is_hp_pct_only() -> void:
	for field: String in ["mana_pct", "target_will_pct"]:
		var leaf := ContractFixtures.leaf(field, "lt", 0.5)
		for errors: Array in _legal_verdicts(field, leaf):
			assert_array(errors).override_failure_message("%s: %s" % [leaf, errors]).is_empty()


## The drift matrix carries verdicts only, so the message is pinned here on
## the same invalid fixtures the oracle's suite names by its code.
func test_the_percent_fixtures_draw_the_pinned_message() -> void:
	for file_name: String in PCT_EFFECT_FIXTURES:
		var path := "%s/fixtures/effect/invalid/%s" % [ContractLoader.contract_dir(), file_name]
		var doc: Dictionary = ContractFixtures.load_doc(self, path)
		(
			assert_array(ContractLoader.validate("effect", doc))
			. override_failure_message(file_name)
			. is_equal(["%s.%s" % [SIMPLE_WHERE, PCT_MESSAGE]])
		)
	var motif_path := (
		"%s/fixtures/motif/invalid/09_where_hp_pct_fraction.json" % ContractLoader.contract_dir()
	)
	var motif: Dictionary = ContractFixtures.load_doc(self, motif_path)
	assert_array(ContractLoader.validate("motif", motif)).is_equal(
		["%s.all[0].%s" % [MOTIF_WHERE, PCT_MESSAGE]]
	)


## The validator's errors for `leaf` in every placement its field is legal in.
func _legal_verdicts(field: String, leaf: Dictionary) -> Array:
	var verdicts: Array = []
	if not field in ContractConditionChecks.resolution_fields():
		verdicts.append(
			ContractLoader.validate("effect", ContractFixtures.effect_with_when(self, leaf))
		)
		verdicts.append(
			ContractLoader.validate("effect", ContractFixtures.aura_with_when(self, leaf))
		)
	if not field in ContractConditionChecks.world_fields():
		verdicts.append(ContractLoader.validate("motif", ContractFixtures.motif_with_where(leaf)))
	return verdicts


func test_infused_type_eq_null_is_refused() -> void:
	var leaf := ContractFixtures.leaf(
		ContractConditionChecks.EVENT_CTX_INFUSED_TYPE_FIELD, "eq", null
	)
	(
		assert_array(ContractLoader.validate("motif", ContractFixtures.motif_with_where(leaf)))
		. is_equal(
			[
				(
					"%s.value: expected %s for %s"
					% [
						MOTIF_WHERE,
						ContractConditionChecks.KIND_LABELS[
							ContractConditionChecks.KIND_DAMAGE_TYPE
						],
						ContractConditionChecks.EVENT_CTX_INFUSED_TYPE_FIELD,
					]
				)
			]
		)
	)


func test_streak_is_ordered_under_where() -> void:
	for op: String in NUMBER_OPS:
		var leaf := ContractFixtures.leaf(ContractConditionChecks.EVENT_CTX_STREAK_FIELD, op, 2)
		(
			assert_array(ContractLoader.validate("motif", ContractFixtures.motif_with_where(leaf)))
			. override_failure_message(op)
			. is_empty()
		)


func test_infused_type_and_streak_are_refused_under_when() -> void:
	for field: String in [
		ContractConditionChecks.EVENT_CTX_INFUSED_TYPE_FIELD,
		ContractConditionChecks.EVENT_CTX_STREAK_FIELD,
	]:
		var leaf := ContractFixtures.leaf(field, "eq", MATCHING[field])
		(
			assert_array(
				ContractLoader.validate("effect", ContractFixtures.effect_with_when(self, leaf))
			)
			. is_equal(
				[
					(
						"%s.field: %s is known only after the verb resolves and is legal under where only"
						% [SIMPLE_WHERE, field]
					)
				]
			)
		)


func test_a_clash_field_refuses_null_and_a_truthy_number_is_no_opening() -> void:
	for pair: Array in [
		[ContractConditionChecks.EVENT_CTX_MET_BY_FIELD, null],
		[ContractConditionChecks.EVENT_CTX_PRESSURE_FIELD, null],
		[ContractConditionChecks.EVENT_CTX_OPENING_FIELD, null],
		[ContractConditionChecks.EVENT_CTX_OPENING_FIELD, 1],
	]:
		var kind: String = ContractConditionChecks.kind_for_field(pair[0])
		var leaf := ContractFixtures.leaf(pair[0], "eq", pair[1])
		(
			assert_array(ContractLoader.validate("motif", ContractFixtures.motif_with_where(leaf)))
			. is_equal(
				[
					(
						"%s.value: expected %s for %s"
						% [MOTIF_WHERE, ContractConditionChecks.KIND_LABELS[kind], pair[0]]
					)
				]
			)
		)


func test_only_pressure_is_ordered_among_the_clash_fields() -> void:
	for op: String in NUMBER_OPS:
		var leaf := ContractFixtures.leaf(ContractConditionChecks.EVENT_CTX_PRESSURE_FIELD, op, 1.2)
		(
			assert_array(ContractLoader.validate("motif", ContractFixtures.motif_with_where(leaf)))
			. override_failure_message(op)
			. is_empty()
		)
	for field: String in [
		ContractConditionChecks.EVENT_CTX_MET_BY_FIELD,
		ContractConditionChecks.EVENT_CTX_OPENING_FIELD,
	]:
		var leaf := ContractFixtures.leaf(field, "ge", MATCHING[field])
		(
			assert_array(ContractLoader.validate("motif", ContractFixtures.motif_with_where(leaf)))
			. is_equal(["%s.op: ge is not legal for %s" % [MOTIF_WHERE, field]])
		)
