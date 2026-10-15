class_name ContractFixtures
extends RefCounted

## The golden-fixture I/O the contract suites share: reading one fixture
## document, listing a doc type's `valid` or `invalid` directory, sweeping that
## directory for its verdicts, and judging `link_message` fixtures named one by
## one. Each helper takes the calling suite and asserts through it. Not a test
## suite itself; `scripts/game-tests.sh` excludes it. Carved out of
## `test_contract_loader.gd` when that suite split by document (#712).


static func load_doc(suite: GdUnitTestSuite, path: String) -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	suite.assert_bool(file != null).override_failure_message("cannot read %s" % path).is_true()
	if file == null:
		return {}
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	(
		suite
		. assert_bool(parsed is Dictionary)
		. override_failure_message("%s is not an object" % path)
		. is_true()
	)
	if not parsed is Dictionary:
		return {}
	return parsed


static func fixture_paths(suite: GdUnitTestSuite, doc_type: String, kind: String) -> Array:
	var dir_path := "%s/fixtures/%s/%s" % [ContractLoader.contract_dir(), doc_type, kind]
	var dir := DirAccess.open(dir_path)
	(
		suite
		. assert_bool(dir != null)
		. override_failure_message("no fixture dir at %s" % dir_path)
		. is_true()
	)
	if dir == null:
		return []
	var paths: Array = []
	for file_name in dir.get_files():
		if file_name.ends_with(".json"):
			paths.append("%s/%s" % [dir_path, file_name])
	paths.sort()
	return paths


static func assert_fixture_verdicts(suite: GdUnitTestSuite, doc_type: String) -> void:
	var valid_paths := fixture_paths(suite, doc_type, "valid")
	suite.assert_int(valid_paths.size()).is_greater(0)
	for path in valid_paths:
		var errors: Array = ContractLoader.validate(doc_type, load_doc(suite, path))
		(
			suite
			. assert_array(errors)
			. override_failure_message(
				"%s should be accepted, got %s" % [path.get_file(), str(errors)]
			)
			. is_empty()
		)

	var invalid_paths := fixture_paths(suite, doc_type, "invalid")
	suite.assert_int(invalid_paths.size()).is_greater(0)
	for path in invalid_paths:
		var errors: Array = ContractLoader.validate(doc_type, load_doc(suite, path))
		(
			suite
			. assert_array(errors)
			. override_failure_message("%s should be rejected, got no errors" % path.get_file())
			. is_not_empty()
		)


## Judges `link_message` fixtures named one by one, where `assert_fixture_verdicts`
## globs a whole directory. Every caller is a link_message suite
## (`test_contract_link_message.gd` and `test_contract_link_downed.gd`) — the floor
## cases each load a single document to edit — so the doc type is fixed rather than
## taken as an argument; a second doc type needing lists of names is what would
## earn the parameter.
static func assert_named_fixtures(
	suite: GdUnitTestSuite, kind: String, file_names: Array, expect_valid: bool
) -> void:
	for file_name in file_names:
		var path := (
			"%s/fixtures/%s/%s/%s"
			% [ContractLoader.contract_dir(), ContractLoader.LINK_MESSAGE_DOC_TYPE, kind, file_name]
		)

		var errors: Array = ContractLoader.validate(
			ContractLoader.LINK_MESSAGE_DOC_TYPE, load_doc(suite, path)
		)

		if expect_valid:
			(
				suite
				. assert_array(errors)
				. override_failure_message(
					"%s should be accepted, got %s" % [file_name, str(errors)]
				)
				. is_empty()
			)
		else:
			(
				suite
				. assert_array(errors)
				. override_failure_message("%s should be rejected, got no errors" % file_name)
				. is_not_empty()
			)
