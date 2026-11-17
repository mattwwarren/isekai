extends GdUnitTestSuite

# RFC 0018 A1 (#1078): every screen under `game/ui/` that extends `ModalFrame`
# draws from `UITokens` (D-TOKENS). No local colour constant or named colour,
# no literal font size, a button height that is a token, and a title built by
# `ModalFrame._title_label`. Colour literals are the colour suite's job
# (`test_ui_color_literals.gd`); this suite covers what that one cannot see.
# The scanning is generic and lives in `SourceSweep`; only the policy (the
# allowlists below) lives here.

const ROOT := "res://ui"
const MODAL_FRAME := "res://ui/modal_frame.gd"
const MIN_SUBCLASSES := 10
const MUST_FIND: Array[String] = ["res://ui/armed_screen.gd", "res://ui/battle_action_menu.gd"]
## The one subclass with no title: the battle bar is a dock, not a dialog.
const UNTITLED: Array[String] = ["res://ui/battle_action_menu.gd"]
## Colour constants a screen declared before the tokens, now the tokens' job.
const BANNED_CONSTS: Array[String] = [
	"BACKDROP",
	"PANEL_COLOR",
	"ACCENT",
	"MUTED",
	"MUTED_COLOR",
	"TEXT_COLOR",
	"STATUS_COLOR",
	"PLAYER_COLOR",
	"NPC_COLOR",
]
## Callee and the index of its font-size argument.
const FONT_SIZE_CALLS := {
	"_label": 1,
	"_add_label": 3,
	"add_theme_font_size_override": 1,
}
const BUTTON_HEIGHT_TOKENS: Array[String] = [
	"UITokens.BUTTON_HEIGHT",
	"UITokens.BUTTON_HEIGHT_TOUCH",
	"UITokens.BUTTON_HEIGHT_COMPACT",
]
## D1: the button-height constants, each of which must be a bare token.
const BUTTON_HEIGHT_CONSTS := {
	"res://ui/level_up_screen.gd": ["CHOICE_MIN_HEIGHT"],
	"res://ui/origin_screen.gd": ["ROW_HEIGHT"],
	"res://ui/bottom_screen.gd": ["ROW_HEIGHT"],
	"res://ui/join_screen.gd": ["KEYPAD_KEY_HEIGHT_PX"],
	"res://ui/armed_screen.gd": ["BUTTON_HEIGHT_PX"],
	"res://ui/battle_action_menu.gd": ["BUTTON_HEIGHT_PX"],
}
## Layout pitch, not a button height: a text-line, row or region pitch. These
## stay numeric and their values are never examined.
const PITCH_CONSTS := {
	"res://ui/level_up_screen.gd": ["CHOICE_LINE_HEIGHT"],
	"res://ui/armed_screen.gd": ["ROW_HEIGHT_PX"],
}
## D2: the button and entry nodes (by variable name) whose `size` or
## `custom_minimum_size` height must not be a bare number.
const SIZED_NODES := {
	"res://ui/level_up_screen.gd": ["button", "_back_button"],
	"res://ui/game_over_screen.gd": ["restart_button"],
	"res://ui/run_event_screen.gd": ["button"],
	"res://ui/origin_screen.gd": ["button"],
	"res://ui/bottom_screen.gd": ["button"],
	"res://ui/account_screen.gd": ["button"],
	"res://ui/conversation_screen.gd": ["_input", "_send"],
	"res://ui/join_screen.gd": ["play", "_entry", "join_button", "key"],
	"res://ui/armed_screen.gd": ["button"],
	# The bar's rows are sized by `_place` from packer rects (#1169), not by a named assignment,
	# so only its button is listed.
	"res://ui/battle_action_menu.gd": ["button"],
}

var _extends_modal_frame := RegEx.create_from_string("^extends\\s+ModalFrame\\b")
var _const_name := RegEx.create_from_string("^\\s*const\\s+(\\w+)")
var _named_colour := RegEx.create_from_string("\\bColor\\.[A-Z]")
var _int_literal := RegEx.create_from_string("^\\d+$")
var _number_literal := RegEx.create_from_string("^\\d+(\\.\\d*)?$")


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


## Proves the sweep can fail: a walk that found no subclass would pass the rest.
func test_the_sweep_finds_every_modal_frame_subclass() -> void:
	var found := modal_frame_subclasses()
	assert_int(found.size()).is_greater_equal(MIN_SUBCLASSES)
	for path: String in MUST_FIND:
		assert_bool(found.has(path)).override_failure_message(path).is_true()
	assert_bool(found.has(MODAL_FRAME)).is_false()
	for path: String in SIZED_NODES:
		assert_bool(found.has(path)).override_failure_message(path).is_true()


func test_no_subclass_declares_a_local_colour_constant() -> void:
	_assert_clean("declares a colour the tokens own", banned_const_lines)


func test_no_subclass_uses_a_named_colour() -> void:
	_assert_clean("names a Color constant; use a UITokens colour", named_colour_lines)


func test_no_subclass_passes_a_literal_font_size() -> void:
	_assert_clean("passes a literal font size; use a UITokens.FONT_* size", literal_font_sizes)


func test_every_button_height_constant_is_a_token() -> void:
	_assert_clean("sets a button height that is not a bare token", button_height_consts)


func test_no_button_or_entry_is_sized_with_a_literal_height() -> void:
	_assert_clean("sizes a button with a literal height", literal_node_heights)


func test_every_height_constant_is_classified() -> void:
	_assert_clean(
		(
			"declares a *HEIGHT* constant that is neither a button height nor layout"
			+ " pitch; classify it in this suite"
		),
		unclassified_heights
	)


func test_every_titled_subclass_builds_its_title_with_the_helper() -> void:
	_assert_clean("builds no title with ModalFrame._title_label", missing_title)


## Self-tests: the same functions on injected text.


func test_a_banned_constant_is_flagged() -> void:
	assert_array(banned_const_lines("p", "const ACCENT := UITokens.INK")).is_equal(["p:1 ACCENT"])
	assert_array(banned_const_lines("p", "const ACCENT_GAP := 4.0")).is_empty()


func test_a_named_colour_is_flagged_and_one_in_a_string_or_comment_is_not() -> void:
	assert_array(named_colour_lines("p", "var c := Color.WHITE")).is_equal(["p:1"])
	assert_array(named_colour_lines("p", 'var s := "Color.WHITE"  # Color.RED')).is_empty()


func test_a_literal_font_size_is_flagged() -> void:
	assert_array(literal_font_sizes("p", 'var l := _label("x", 13)')).is_equal(["p:1 _label 13"])
	var multi := 'var l := _add_label(\n\tpanel,\n\t"Title",\n\t"x",\n\t26,\n\tUITokens.ACCENT\n)'
	assert_array(literal_font_sizes("p", multi)).is_equal(["p:1 _add_label 26"])
	var override := 'b.add_theme_font_size_override("font_size", 18)'
	assert_array(literal_font_sizes("p", override)).is_equal(
		["p:1 add_theme_font_size_override 18"]
	)


func test_a_token_font_size_a_nested_call_or_a_signature_is_not_flagged() -> void:
	for clean: String in [
		'_label("Press 1 or %d" % max(1, n), UITokens.FONT_BODY)',
		"func _label(text: String, font_size: int) -> Label:",
		'_title_label("x")',
		'_label("13, 14", UITokens.FONT_CAPTION)',
	]:
		assert_array(literal_font_sizes("p", clean)).override_failure_message(clean).is_empty()


func test_a_numeric_button_height_constant_is_flagged() -> void:
	var path := "res://ui/origin_screen.gd"
	assert_array(button_height_consts(path, "const ROW_HEIGHT := 44.0")).is_equal(
		["%s:1 ROW_HEIGHT" % path]
	)
	var scaled := "const ROW_HEIGHT := UITokens.BUTTON_HEIGHT * 2.0"
	assert_array(button_height_consts(path, scaled)).is_equal(["%s:1 ROW_HEIGHT" % path])
	(
		assert_array(button_height_consts(path, "const ROW_HEIGHT := UITokens.BUTTON_HEIGHT_TOUCH"))
		. is_empty()
	)
	assert_array(button_height_consts(path, "const ROW_STEP := 48.0")).is_equal(
		["%s ROW_HEIGHT is not declared" % path]
	)


func test_an_unclassified_height_is_flagged_and_pitch_is_not() -> void:
	var level_up := "res://ui/level_up_screen.gd"
	assert_array(unclassified_heights(level_up, "const FOO_HEIGHT := 12.0")).is_equal(
		["%s:1 FOO_HEIGHT" % level_up]
	)
	assert_array(unclassified_heights(level_up, "const CHOICE_LINE_HEIGHT := 22.0")).is_empty()
	var bar := "res://ui/battle_action_menu.gd"
	# #1169: the bar's own heights come from the packer, so a literal one is unclassified.
	assert_array(unclassified_heights(bar, "const BAR_HEIGHT := 10.0")).is_equal(
		["%s:1 BAR_HEIGHT" % bar]
	)
	(
		assert_array(unclassified_heights(bar, "const BUTTON_HEIGHT_PX := UITokens.BUTTON_HEIGHT"))
		. is_empty()
	)


func test_a_literal_node_height_is_flagged_and_a_named_one_is_not() -> void:
	var path := "res://ui/run_event_screen.gd"
	assert_array(literal_node_heights(path, "button.size = Vector2(10.0, 38.0)")).is_equal(
		["%s:1 button" % path]
	)
	for clean: String in [
		"button.size = Vector2(w, UITokens.BUTTON_HEIGHT)",
		"title.size = Vector2(10.0, 42.0)\nbutton.size = Vector2(w, h)",
		"_back_button.size = Vector2(10.0, 42.0)\nbutton.size = Vector2(w, h)",
	]:
		assert_array(literal_node_heights(path, clean)).override_failure_message(clean).is_empty()
	assert_array(literal_node_heights(path, "title.size = Vector2(10.0, 42.0)")).is_equal(
		["%s button is never sized" % path]
	)


func test_a_missing_title_helper_is_flagged() -> void:
	var path := "res://ui/run_event_screen.gd"
	assert_array(missing_title(path, 'var t := _label("x", UITokens.FONT_TITLE)')).is_equal([path])
	assert_array(missing_title(path, 'var t := _title_label("x")')).is_empty()
	assert_array(missing_title(UNTITLED[0], "var t := 1")).is_empty()


func test_calls_reads_multi_line_and_nested_arguments() -> void:
	var text := 'x := _label(\n\t"a, b" % max(1, n),\n\t[1, 2],\n\tf(3)\n)\n_title_label("t")'
	var found := SourceSweep.calls(text, "_label")
	assert_int(found.size()).is_equal(1)
	assert_int(found[0]["line"]).is_equal(1)
	var args: Array[String] = found[0]["args"]
	assert_int(args.size()).is_equal(3)
	assert_str(args[0]).is_equal('"    " % max(1, n)')
	assert_str(args[1]).is_equal("[1, 2]")
	assert_str(args[2]).is_equal("f(3)")
	assert_int(SourceSweep.calls(text, "_title_label")[0]["line"]).is_equal(6)
	assert_array(SourceSweep.calls("x := _add_label(1, 2)", "_label")).is_empty()
	assert_int(SourceSweep.calls("obj._label(1, 2)", "_label").size()).is_equal(1)
	assert_array(SourceSweep.calls("# _label(1, 2)", "_label")).is_empty()


func test_blank_strings_keeps_quotes_and_length() -> void:
	assert_str(SourceSweep.blank_strings('a("x\\"y", \'z\')')).is_equal("a(\"    \", ' ')")


## The sweep.


func modal_frame_subclasses() -> Array[String]:
	var scripts: Array[String] = []
	SourceSweep.collect_gd_files(ROOT, [], scripts)
	var found: Array[String] = []
	for path: String in scripts:
		if path == MODAL_FRAME:
			continue
		for line: String in FileAccess.get_file_as_string(path).split("\n"):
			if _extends_modal_frame.search(SourceSweep.split_comment(line)[0]) != null:
				found.append(path)
				break
	return found


## Rule A.
func banned_const_lines(path: String, text: String) -> Array[String]:
	var found: Array[String] = []
	var lines := text.split("\n")
	for index: int in lines.size():
		var hit := _const_name.search(SourceSweep.split_comment(lines[index])[0])
		if hit != null and BANNED_CONSTS.has(hit.get_string(1)):
			found.append("%s:%d %s" % [path, index + 1, hit.get_string(1)])
	return found


## Rule B.
func named_colour_lines(path: String, text: String) -> Array[String]:
	var found: Array[String] = []
	var lines := text.split("\n")
	for index: int in lines.size():
		var code := SourceSweep.blank_strings(SourceSweep.split_comment(lines[index])[0])
		if _named_colour.search(code) != null:
			found.append("%s:%d" % [path, index + 1])
	return found


## Rule C: only the size argument is read.
func literal_font_sizes(path: String, text: String) -> Array[String]:
	var found: Array[String] = []
	for callee: String in FONT_SIZE_CALLS:
		var at: int = FONT_SIZE_CALLS[callee]
		for found_call: Dictionary in SourceSweep.calls(text, callee):
			var args: Array[String] = found_call["args"]
			if args.size() > at and _int_literal.search(args[at]) != null:
				found.append("%s:%d %s %s" % [path, found_call["line"], callee, args[at]])
	return found


## Rule D1: each listed constant is declared and is a bare button-height token.
func button_height_consts(path: String, text: String) -> Array[String]:
	var found: Array[String] = []
	var lines := text.split("\n")
	for const_name: String in BUTTON_HEIGHT_CONSTS.get(path, []):
		var declaration := RegEx.create_from_string(
			"^\\s*const\\s+" + const_name + "\\s*(?::\\s*\\w+)?\\s*:?=\\s*(.+)$"
		)
		var declared := false
		for index: int in lines.size():
			var hit := declaration.search(SourceSweep.split_comment(lines[index])[0])
			if hit == null:
				continue
			declared = true
			if not BUTTON_HEIGHT_TOKENS.has(hit.get_string(1).strip_edges()):
				found.append("%s:%d %s" % [path, index + 1, const_name])
		if not declared:
			found.append("%s %s is not declared" % [path, const_name])
	return found


## Rule D2: a listed node's height is never a bare number, and each listed node
## is sized somewhere, so a rename cannot empty the check.
func literal_node_heights(path: String, text: String) -> Array[String]:
	var found: Array[String] = []
	var lines := text.split("\n")
	var vectors := SourceSweep.calls(text, "Vector2")
	for node: String in SIZED_NODES.get(path, []):
		var assignment := RegEx.create_from_string(
			"(?<![\\w.])" + node + "\\.(?:size|custom_minimum_size)\\s*="
		)
		var sized := false
		for index: int in lines.size():
			var code := SourceSweep.blank_strings(SourceSweep.split_comment(lines[index])[0])
			var hit := assignment.search(code)
			if hit == null:
				continue
			sized = true
			for found_call: Dictionary in vectors:
				var args: Array[String] = found_call["args"]
				if found_call["line"] != index + 1 or args.size() < 2:
					continue
				if _number_literal.search(args[1]) != null:
					found.append("%s:%d %s" % [path, index + 1, node])
				break
		if not sized:
			found.append("%s %s is never sized" % [path, node])
	return found


## Rule D3: a `*HEIGHT*` constant is a listed button height or listed pitch.
func unclassified_heights(path: String, text: String) -> Array[String]:
	var found: Array[String] = []
	var known: Array = BUTTON_HEIGHT_CONSTS.get(path, []) + PITCH_CONSTS.get(path, [])
	var lines := text.split("\n")
	for index: int in lines.size():
		var hit := _const_name.search(SourceSweep.split_comment(lines[index])[0])
		if hit == null:
			continue
		var const_name := hit.get_string(1)
		if const_name.contains("HEIGHT") and not known.has(const_name):
			found.append("%s:%d %s" % [path, index + 1, const_name])
	return found


## Rule E.
func missing_title(path: String, text: String) -> Array[String]:
	if UNTITLED.has(path) or not SourceSweep.calls(text, "_title_label").is_empty():
		return []
	return [path]


func _assert_clean(what: String, rule: Callable) -> void:
	var offenders: Array[String] = []
	for path: String in modal_frame_subclasses():
		offenders.append_array(rule.call(path, FileAccess.get_file_as_string(path)))
	(
		assert_array(offenders)
		. override_failure_message("%s:\n%s" % [what, "\n".join(offenders)])
		. is_empty()
	)
