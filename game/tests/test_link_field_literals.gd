extends GdUnitTestSuite

# #234: the game spells the vitals and meditate link field names once, as
# `ContractLinkChecks.*_FIELD` consts. A second spelling is a literal that a
# rename of the wire field leaves behind, and a typo in it reads as an unknown
# key rather than failing. This sweep counts the quoted spellings across every
# script (tests included) and `link_message.json` pins the consts themselves.
#
# The name list is built from the consts, so this file never spells one. To
# bring another payload under the same rule, append its consts to `field_names`.

const ROOT := "res://"
## Third-party code is not ours. Tests are swept on purpose: a literal in a
## suite is as much a second spelling as one in gameplay.
const SKIPPED := ["res://addons"]
const HOME := "res://autoload/contract_link_checks.gd"
const SCHEMA_FILE := "%s/schema/link_message.json"


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_each_link_field_name_is_spelled_once_in_game() -> void:
	var counts := {}
	var homes := {}
	for field_name: String in field_names():
		counts[field_name] = 0
		homes[field_name] = []
	var scripts: Array[String] = []
	SourceSweep.collect_gd_files(ROOT, SKIPPED, scripts)
	for file_path: String in scripts:
		var lines := FileAccess.get_file_as_string(file_path).split("\n")
		for line: String in lines:
			var code := SourceSweep.split_comment(line)[0]
			for field_name: String in field_names():
				var found := quoted_count(code, field_name)
				if found > 0:
					counts[field_name] += found
					(homes[field_name] as Array).append(file_path)
	for field_name: String in field_names():
		(
			assert_int(counts[field_name])
			. override_failure_message(
				(
					(
						"%s is spelled %d times in %s; spell it once, as its ContractLinkChecks"
						+ " const (#234)"
					)
					% [field_name, counts[field_name], homes[field_name]]
				)
			)
			. is_equal(1)
		)
		assert_array(homes[field_name]).is_equal([HOME])


## Proves the sweep can actually fail: a walker that silently visited nothing
## would pass the test above for the wrong reason.
func test_the_sweep_actually_reads_the_games_scripts() -> void:
	var scripts: Array[String] = []
	SourceSweep.collect_gd_files(ROOT, SKIPPED, scripts)
	assert_int(scripts.size()).is_greater(100)
	assert_bool(scripts.has(HOME)).is_true()
	var home_text := FileAccess.get_file_as_string(HOME)
	for field_name: String in field_names():
		assert_int(quoted_count(home_text, field_name)).is_greater(0)


func test_the_sweep_flags_a_literal_and_ignores_a_constant_or_comment() -> void:
	var field_name := ContractLinkChecks.HP_MAX_BONUS_FIELD
	assert_int(quoted_count('var x := "%s"' % field_name, field_name)).is_equal(1)
	assert_int(quoted_count("var x := '%s'" % field_name, field_name)).is_equal(1)
	assert_int(quoted_count('{"%s": 1, "%s": 2}' % [field_name, field_name], field_name)).is_equal(
		2
	)
	for clean: String in [
		"var x := ContractLinkChecks.HP_MAX_BONUS_FIELD",
		'var file := "81_refresh_vitals_%s.json"' % field_name,
		"var x := 1  # the `%s` key" % field_name,
		'# var x := "%s"' % field_name,
	]:
		var code := SourceSweep.split_comment(clean)[0]
		assert_int(quoted_count(code, field_name)).override_failure_message(clean).is_equal(0)


func test_the_vitals_consts_match_the_schema_required_and_properties() -> void:
	var definition: Dictionary = schema_defs()["vitals"]
	var required: Array = definition["required"]
	var properties: Array = (definition["properties"] as Dictionary).keys()
	properties.sort()
	var expected: Array = ContractLinkChecks.VITALS_REQUIRED_FIELDS.duplicate()
	expected.append_array(ContractLinkChecks.VITALS_OPTIONAL_FIELDS)
	expected.sort()

	assert_array(required).is_equal(ContractLinkChecks.VITALS_REQUIRED_FIELDS)
	assert_array(properties).is_equal(expected)
	assert_str(ContractLinkChecks.BODY_MAX_BONUS_FIELD).is_not_empty()
	for field_name: String in [
		ContractLinkChecks.HP_MAX_BONUS_FIELD,
		ContractLinkChecks.WILL_MAX_BONUS_FIELD,
		ContractLinkChecks.MANA_MAX_BONUS_FIELD,
	]:
		assert_bool(ContractLinkChecks.VITALS_REQUIRED_FIELDS.has(field_name)).is_true()
	for field_name: String in [
		ContractLinkChecks.CALM_BONUS_FIELD,
		ContractLinkChecks.BODY_MAX_BONUS_FIELD,
	]:
		assert_bool(ContractLinkChecks.VITALS_OPTIONAL_FIELDS.has(field_name)).is_true()


## Containment only: the meditate payload also carries `actor`, `floor` and
## `t_ms`, which this slice does not name.
func test_the_meditate_consts_are_in_the_schema_required_and_properties() -> void:
	var definition: Dictionary = schema_defs()["meditate"]
	var required: Array = definition["required"]
	var properties: Dictionary = definition["properties"]
	for field_name: String in [
		ContractLinkChecks.EXHAUSTION_CLEARED_FIELD,
		ContractLinkChecks.EXHAUSTION_RESIDUE_FIELD,
	]:
		assert_bool(required.has(field_name)).override_failure_message(field_name).is_true()
		assert_bool(properties.has(field_name)).override_failure_message(field_name).is_true()


## The seven names this slice puts under the rule, from their consts.
func field_names() -> Array[String]:
	return [
		ContractLinkChecks.HP_MAX_BONUS_FIELD,
		ContractLinkChecks.WILL_MAX_BONUS_FIELD,
		ContractLinkChecks.MANA_MAX_BONUS_FIELD,
		ContractLinkChecks.CALM_BONUS_FIELD,
		ContractLinkChecks.BODY_MAX_BONUS_FIELD,
		ContractLinkChecks.EXHAUSTION_CLEARED_FIELD,
		ContractLinkChecks.EXHAUSTION_RESIDUE_FIELD,
	]


## How many times `code` quotes `field_name` whole, in double or single quotes.
func quoted_count(code: String, field_name: String) -> int:
	return code.count('"%s"' % field_name) + code.count("'%s'" % field_name)


## The schema's `$defs`, read at runtime: the authority the consts are pinned to.
func schema_defs() -> Dictionary:
	var schema: Variant = ContractLoader.read_json(SCHEMA_FILE % ContractLoader.contract_dir())
	return (schema as Dictionary)["$defs"]
