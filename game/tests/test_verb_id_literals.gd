extends GdUnitTestSuite

# D-VERBS: the thirteen verb ids are defined once, on `VerbParams`. A raw string
# handed to `modified_spec` is a second spelling of one, and a typo in it reads
# as an unknown verb that resolves to null. The assert in `modified_spec` catches
# that in a debug build; this sweep is the backstop for a release build, where
# the assert is stripped.

const ROOT := "res://"
## Third-party code is not ours, and test suites pass literals on purpose.
const SKIPPED := ["res://addons", "res://tests"]
const LITERAL_CALL_PATTERN := "modified_spec\\(\\s*[\"']"

var _literal_call := RegEx.create_from_string(LITERAL_CALL_PATTERN)


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_no_gameplay_script_passes_a_literal_verb_to_modified_spec() -> void:
	var offenders: Array[String] = []
	var scripts: Array[String] = []
	SourceSweep.collect_gd_files(ROOT, SKIPPED, scripts)
	for file_path: String in scripts:
		var text := FileAccess.get_file_as_string(file_path)
		for line: int in literal_calls(text):
			offenders.append("%s:%d" % [file_path, line])
	(
		assert_array(offenders)
		. override_failure_message(
			(
				(
					"these lines pass a string literal to modified_spec; use a VerbParams"
					+ " constant (D-VERBS):\n%s"
				)
				% "\n".join(offenders)
			)
		)
		. is_empty()
	)


## Proves the sweep can actually fail — a walker that silently visited nothing
## would pass the test above for the wrong reason.
func test_the_sweep_actually_reads_the_games_scripts() -> void:
	var scripts: Array[String] = []
	SourceSweep.collect_gd_files(ROOT, SKIPPED, scripts)
	assert_int(scripts.size()).is_greater(100)
	assert_bool(scripts.has("res://actors/verb_controller.gd")).is_true()


func test_a_literal_fails_and_a_constant_variable_or_comment_does_not() -> void:
	assert_array(literal_calls('x.modified_spec("dodge")')).is_equal([1])
	assert_array(literal_calls("x.modified_spec('dodge')")).is_equal([1])
	assert_array(literal_calls('x.modified_spec( "dodge")')).is_equal([1])
	for clean: String in [
		"x.modified_spec(VerbParams.DODGE)",
		"x.modified_spec(verb)",
		'# modified_spec("dodge") is what this replaced',
		'var n := 0  # modified_spec("dodge") once',
	]:
		assert_array(literal_calls(clean)).override_failure_message(clean).is_empty()


## One-based line numbers of every line whose code (not comment) part passes a
## string literal to `modified_spec`.
func literal_calls(text: String) -> Array[int]:
	var found: Array[int] = []
	var lines := text.split("\n")
	for index: int in lines.size():
		var code := SourceSweep.split_comment(lines[index])[0]
		if _literal_call.search(code) != null:
			found.append(index + 1)
	return found
