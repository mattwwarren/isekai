extends GdUnitTestSuite

# RFC 0018 S2 (#1075): every colour a screen under `game/ui/` draws comes from
# `UITokens`, the one script there allowed a `Color(` literal. The fifty lines
# that predate the token set are a shrink-only baseline, per file and in total:
# a new file, a new line in a baselined file, or `ModalFrame` gaining one fails;
# a file that drops a literal fails until its baseline number is lowered, and
# lowering one number fails until `LEGACY_TOTAL` drops with it. A1 #1078 and
# A2 #1079 empty the baseline. A swap inside one file (one literal removed, one
# added) keeps the count and is not caught.

const ROOT := "res://ui"
const TOKEN_SCRIPT := "res://ui/ui_tokens.gd"
const MODAL_FRAME := "res://ui/modal_frame.gd"
## Matched against the code half of a line only, so a comment that mentions
## `Color(` is never counted. `Color.WHITE` and `-> Color:` do not match.
const COLOR_LITERAL_PATTERN := "\\bColor8?\\("
## Lines with at least one colour literal, per file, measured on 2026-11-15
## (`grep -rcP '\bColor8?\(' game/ui --include=*.gd`, minus `modal_frame.gd`).
const LEGACY_LITERAL_LINES := {
	"res://ui/account_screen.gd": 3,
	"res://ui/battle_action_menu.gd": 2,
	"res://ui/bottom_screen.gd": 4,
	"res://ui/break_status.gd": 1,
	"res://ui/build_screen.gd": 2,
	"res://ui/conversation_screen.gd": 5,
	"res://ui/death_overlay.gd": 1,
	"res://ui/downed_panel.gd": 2,
	"res://ui/game_over_screen.gd": 4,
	"res://ui/intro_sequence.gd": 3,
	"res://ui/level_up_screen.gd": 3,
	"res://ui/origin_screen.gd": 4,
	"res://ui/run_event_screen.gd": 2,
	"res://ui/teach_prompt.gd": 1,
	"res://ui/touch_controls.gd": 10,
	"res://ui/turn_strip.gd": 3,
}
const LEGACY_TOTAL := 50

var _color_literal := RegEx.create_from_string(COLOR_LITERAL_PATTERN)


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_no_unbaselined_ui_script_has_a_colour_literal() -> void:
	var offenders: Array[String] = []
	for file_path: String in _ui_scripts():
		if file_path == TOKEN_SCRIPT or LEGACY_LITERAL_LINES.has(file_path):
			continue
		for line: int in color_literal_lines(FileAccess.get_file_as_string(file_path)):
			offenders.append("%s:%d" % [file_path, line])
	(
		assert_array(offenders)
		. override_failure_message(
			(
				"these lines spell a colour literal; use a UITokens constant:\n%s"
				% "\n".join(offenders)
			)
		)
		. is_empty()
	)


func test_every_baselined_script_holds_exactly_its_baseline() -> void:
	for file_path: String in LEGACY_LITERAL_LINES:
		var found := color_literal_lines(FileAccess.get_file_as_string(file_path)).size()
		var allowed: int = LEGACY_LITERAL_LINES[file_path]
		(
			assert_int(found)
			. override_failure_message(
				(
					(
						"%s has %d colour-literal lines against a baseline of %d: above it,"
						+ " use a UITokens constant; below it, lower the baseline and"
						+ " LEGACY_TOTAL together"
					)
					% [file_path, found, allowed]
				)
			)
			. is_equal(allowed)
		)


func test_modal_frame_has_no_colour_literal() -> void:
	var text := FileAccess.get_file_as_string(MODAL_FRAME)
	assert_bool(text.is_empty()).is_false()
	assert_array(color_literal_lines(text)).is_empty()


func test_the_baseline_total_and_the_swept_total_agree_with_legacy_total() -> void:
	var baseline_sum := 0
	for file_path: String in LEGACY_LITERAL_LINES:
		baseline_sum += LEGACY_LITERAL_LINES[file_path]
	assert_int(baseline_sum).is_equal(LEGACY_TOTAL)
	var swept := 0
	for file_path: String in _ui_scripts():
		if file_path == TOKEN_SCRIPT:
			continue
		swept += color_literal_lines(FileAccess.get_file_as_string(file_path)).size()
	assert_int(swept).is_less_equal(LEGACY_TOTAL)


## Proves the sweep can actually fail: a walker that silently visited nothing
## would pass every case above for the wrong reason.
func test_the_sweep_reads_the_ui_scripts() -> void:
	var scripts := _ui_scripts()
	assert_int(scripts.size()).is_greater(20)
	assert_bool(scripts.has(MODAL_FRAME)).is_true()


func test_every_baseline_key_is_an_existing_file() -> void:
	for file_path: String in LEGACY_LITERAL_LINES:
		assert_bool(FileAccess.file_exists(file_path)).override_failure_message(file_path).is_true()


func test_a_literal_is_flagged_and_a_comment_signature_or_named_colour_is_not() -> void:
	assert_array(color_literal_lines("var c := Color(0, 0, 0)")).is_equal([1])
	assert_array(color_literal_lines('const C := Color("c0392b")')).is_equal([1])
	assert_array(color_literal_lines("var c := Color8(1, 2, 3)")).is_equal([1])
	for clean: String in [
		"# Color(0, 0, 0) is what this replaced",
		"func _panel_color() -> Color:",
		"var c := Color.WHITE",
		"var n := 0  # Color(1, 1, 1) once",
	]:
		assert_array(color_literal_lines(clean)).override_failure_message(clean).is_empty()


## Line-count semantics: three literals on one line count once.
func test_an_injected_line_fails_the_sweep_and_counts_lines_not_literals() -> void:
	var text := "extends Node\n\nvar a := Color(1, 0, 0).lerp(Color(0, 1, 0), Color(0, 0, 1).r)\n"
	assert_array(color_literal_lines(text)).is_equal([3])


func _ui_scripts() -> Array[String]:
	var scripts: Array[String] = []
	SourceSweep.collect_gd_files(ROOT, [], scripts)
	return scripts


## One-based line numbers of every line whose code (not comment) half spells a
## `Color(` or `Color8(` literal.
func color_literal_lines(text: String) -> Array[int]:
	var found: Array[int] = []
	var lines := text.split("\n")
	for index: int in lines.size():
		var code := SourceSweep.split_comment(lines[index])[0]
		if _color_literal.search(code) != null:
			found.append(index + 1)
	return found
