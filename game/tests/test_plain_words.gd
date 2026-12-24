extends GdUnitTestSuite

# D-PLAIN (RFC 0018): every screen speaks plain words, one word per concept.
# This suite is the gate. `tests/fixtures/plain_words.json` holds the retired
# words, the card and persona allow-list and a shrink-only baseline of today's
# violations; `docs/glossary.md` holds the plain word for each concept. The
# sweep fails on a retired word in a player-facing string, and the glossary
# is held to the data file so neither drifts.
#
# Two layers, kept apart so each test pins one thing:
#   * `extract_literals(path, source)` decides which literals of a file are
#     scanned. It owns every scope rule.
#   * `retired_hits(text, entries)` takes one already-selected string and
#     returns the ids of the retired entries it hits. It knows nothing of files.
#
# Extractor rules. Per line, a `"""` block is skipped, a comment is cut with
# `SourceSweep.split_comment`, and `"..."` and `'...'` are tokenised with
# backslash escapes. `&"..."` and `^"..."` are identifiers, not text. Literals
# of one statement that are separated only by whitespace and `+` (also across
# a line break) are joined into one logical string, reported at the first
# piece's line. A `%`-format string is matched as its template. A literal
# inside `print(`, `push_error(`, `push_warning(` or `assert(`, including the
# continuation lines of such a call, is a log sink and is skipped. Also
# skipped: a `res://` or `user://` literal, a path (a `/` and no space, or a
# file suffix) and a key position (directly after an index `[` or a
# `.get(`/`.has(`/`.erase(`/`.get_or_add(`/`.get_value(`/`.set_value(` call,
# or directly followed by `:` or the `]` of an index). Under `res://ui/` every
# remaining literal is scanned; elsewhere only a literal that holds a space.
# One hit counts per (literal, retired id), however often it matches.
#
# Known limits. `"""` strings are not scanned. A string built at runtime from
# several variables is not scanned. Text in `.json`, `.tres` and `.tscn` is
# not scanned; no tracked `.tscn` carries a `text =`, so scripts are the only
# string home. A literal that reaches the player through a constant is scanned
# at the constant, not at the use.
#
# `known_violations` is a temporary baseline, not an exemption: it only
# shrinks. A row that is exceeded, or that no longer occurs in full, fails,
# the way `KNOWN_UNFIXED` does in `test_floor_openings.gd`. A change that
# rewords a baselined string edits `plain_words.json` in the same change.

const ClashWords = preload("res://ui/clash_words.gd")
const RankLook = preload("res://ui/rank_look.gd")
const ROOT := "res://"
## Third-party code, test suites and the dev harness are not player-facing.
const SKIPPED := ["res://addons", "res://tests", "res://tools"]
const DATA_PATH := "res://tests/fixtures/plain_words.json"
const UI_PREFIX := "res://ui/"
const RETIRED_HEADING := "## Retired from screens"
const SAY_HEADER := "Say"
const TRIPLE := '"""'
const LOG_SINKS: Array[String] = ["print", "push_error", "push_warning", "assert"]
const KEY_CALLS: Array[String] = [
	".get(", ".has(", ".erase(", ".get_or_add(", ".get_value(", ".set_value("
]
const PATH_SUFFIXES: Array[String] = [".json", ".gd", ".tscn", ".tres", ".cfg"]
const ALLOW_KINDS: Array[String] = ["card", "persona"]
const APPROVED_ALLOW_FILES := {
	"res://ui/intro_sequence.gd": "card",
	"res://floors/record_rumors.gd": "persona",
}
const RETIRED_FIELDS: Array[String] = ["id", "plain", "concept", "example"]
const PHRASES_WITH_NO_RETIRED_WORD: Array[String] = [
	"Your turn.",
	"YOUR TURN  •  choose an action",
	"Talk [T]",
	"go back",
	"go on",
	"Body is in the red: 30 below empty. Verbs can fail.",
	"Go back up. The way up is ten refilled floors. You keep what you hold.",
	"Go on.",
	"%d upgrade point(s)",
	"Hold Esc to skip",
	"Hold to skip",
	"Next",
	"Skip",
]
const SAMPLE_TABLES := (
	"intro text\n"
	+ "| id | Plain word | Pattern | Where used |\n"
	+ "| --- | --- | --- | --- |\n"
	+ "| `body_self` | you | `\\b(your\\|this) body\\b` | run/run_armed.gd:28 |\n"
	+ "| `body_other` | enemy | `\\b(a\\|b) bod(y\\|ies)\\b` | x.gd:1 |\n"
	+ "\n"
	+ "| Concept | Say |\n"
	+ "|---|---|\n"
	+ "| a | Hello there |\n"
)

static var _compiled: Dictionary = {}
static var _pipe := RegEx.create_from_string("(?<!\\\\)\\|")
static var _code_span := RegEx.create_from_string("`([^`]+)`")
var _loaded: Dictionary = {}


## One pass over a script's lines: the scan state the extractor rules need.
class LiteralScan:
	extends RefCounted

	var found: Array[Dictionary] = []
	var in_ui := false
	var _in_triple := false
	var _stack: Array[String] = []
	var _ident := ""
	var _open := false
	var _clean := false
	var _text := ""
	var _line := 0
	var _prev := ""
	var _prev_indexed := false
	var _sink := false

	func scan(source: String) -> void:
		var lines := source.split("\n")
		for index: int in lines.size():
			_scan_line(lines[index], index + 1)
		_flush("")

	func _scan_line(raw: String, line_no: int) -> void:
		var code := raw
		if not _in_triple:
			code = SourceSweep.split_comment(raw)[0]
		var fences := code.count(TRIPLE)
		if _in_triple:
			if fences % 2 == 1:
				_in_triple = false
			return
		if fences > 0:
			_flush("")
			_in_triple = fences % 2 == 1
			return
		_scan_code(code, line_no)

	func _scan_code(code: String, line_no: int) -> void:
		var index := 0
		while index < code.length():
			var character := code[index]
			var is_quote := character == '"' or character == "'"
			var next_is_quote := index + 1 < code.length() and code[index + 1] in ['"', "'"]
			if is_quote:
				index = _take_literal(code, index, line_no, false)
			elif (character == "&" or character == "^") and next_is_quote:
				_break_gap(character)
				index = _take_literal(code, index + 1, line_no, true)
			else:
				_take_character(code, index, character)
				index += 1

	func _take_character(code: String, index: int, character: String) -> void:
		if character == " " or character == "\t" or character == "\r" or character == "+":
			_ident = ""
			return
		_break_gap(character)
		if _is_ident_char(character):
			_ident += character
			return
		if character == "(":
			_stack.append("k" if LOG_SINKS.has(_ident) else "(")
		elif character == "[":
			var before := code[index - 1] if index > 0 else ""
			var indexing := before == ")" or before == "]" or _is_ident_char(before)
			_stack.append("i" if indexing else "[")
		elif character == "{":
			_stack.append("{")
		elif character in [")", "]", "}"] and not _stack.is_empty():
			_stack.pop_back()
		_ident = ""

	func _is_ident_char(character: String) -> bool:
		if character.is_empty():
			return false
		return (
			character == "_"
			or character.to_lower() != character.to_upper()
			or character.is_valid_int()
		)

	## Reads the literal whose opening quote is at `start`; returns the index
	## just past its closing quote. `skip` reads an identifier literal and drops it.
	func _take_literal(code: String, start: int, line_no: int, skip: bool) -> int:
		var quote := code[start]
		var text := ""
		var index := start + 1
		while index < code.length() and code[index] != quote:
			var character := code[index]
			if character == "\\" and index + 1 < code.length():
				index += 1
				text += _unescape(code[index])
			else:
				text += character
			index += 1
		_ident = ""
		if skip:
			return index + 1
		if _open and _clean:
			_text += text
		else:
			_open = true
			_text = text
			_line = line_no
			_prev = code.substr(0, start).rstrip(" \t")
			_prev_indexed = not _stack.is_empty() and _stack.back() == "i"
			_sink = _stack.has("k")
		_clean = true
		return index + 1

	func _unescape(character: String) -> String:
		match character:
			"n":
				return "\n"
			"t":
				return "\t"
		return character

	func _break_gap(character: String) -> void:
		if _open:
			_flush(character)
		_clean = false

	func _flush(next_character: String) -> void:
		if not _open:
			return
		_open = false
		_clean = false
		if _sink or not _scanned(_text, next_character):
			return
		found.append({"line": _line, "text": _text})

	func _scanned(text: String, next_character: String) -> bool:
		if text.begins_with("res://") or text.begins_with("user://"):
			return false
		if text.contains("/") and not text.contains(" "):
			return false
		for suffix: String in PATH_SUFFIXES:
			if text.ends_with(suffix):
				return false
		if _is_key(next_character):
			return false
		return in_ui or text.contains(" ")

	func _is_key(next_character: String) -> bool:
		if next_character == ":":
			return true
		var top_is_index: bool = not _stack.is_empty() and _stack.back() == "i"
		if next_character == "]" and top_is_index:
			return true
		if _prev.ends_with("[") and _prev_indexed:
			return true
		for call: String in KEY_CALLS:
			if _prev.ends_with(call):
				return true
		return false


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_the_sweep_actually_reads_the_games_scripts() -> void:
	var scripts: Array[String] = []
	SourceSweep.collect_gd_files(ROOT, SKIPPED, scripts)
	assert_int(scripts.size()).is_greater(100)
	assert_bool(scripts.has("res://ui/level_up_screen.gd")).is_true()
	for path: String in scripts:
		assert_bool(path.begins_with("res://tests") or path.begins_with("res://tools")).is_false()


func test_matcher_flags_a_retired_word_and_ignores_the_rest() -> void:
	var entries: Array = _data()["retired"]
	for flagged: String in [
		"The oracle is working",
		"%d build point(s)",
		"%d reward(s) waiting",
		"TURN %d",
		"%s can be taught — press T",
	]:
		(
			assert_array(retired_hits(flagged, entries))
			. override_failure_message(flagged)
			. is_not_empty()
		)
	var insensitive := [{"id": "w", "word": "rite"}]
	for flagged: String in ["A RITE", "two rites", "rite(s)"]:
		assert_array(retired_hits(flagged, insensitive)).override_failure_message(flagged).is_equal(
			["w"]
		)
	assert_array(retired_hits("write it", insensitive)).is_empty()
	var sensitive := [{"id": "cs", "pattern": "press T", "case_sensitive": true}]
	assert_array(retired_hits("press T", sensitive)).is_equal(["cs"])
	assert_array(retired_hits("press t", sensitive)).is_empty()
	for plain: String in PHRASES_WITH_NO_RETIRED_WORD:
		assert_array(retired_hits(plain, entries)).override_failure_message(plain).is_empty()


func test_extractor_joins_concatenated_literals() -> void:
	var entries: Array = _data()["retired"]
	var joined := extract_literals("res://run/x.gd", 'var s := ("The oracle is "\n\t+ "checking")')
	assert_array(_texts(joined)).is_equal(["The oracle is checking"])
	assert_int(int(joined[0]["line"])).is_equal(1)
	assert_array(retired_hits(joined[0]["text"], entries)).contains(["oracle"])
	var split := extract_literals(
		"res://run/x.gd", 'var t := "Take one of the things " + "it named."'
	)
	assert_array(_texts(split)).is_equal(["Take one of the things it named."])
	assert_array(retired_hits(split[0]["text"], entries)).contains(["things_named"])


func test_extractor_reads_format_strings_match_returns_and_quotes() -> void:
	var entries: Array = _data()["retired"]
	var formatted := extract_literals("res://ui/x.gd", 'var s := "%d reward(s) waiting" % [n]')
	assert_array(_texts(formatted)).is_equal(["%d reward(s) waiting"])
	assert_array(retired_hits(formatted[0]["text"], entries)).contains(["reward"])
	var returned := extract_literals(
		"res://resources/x.gd",
		'\tmatch kind:\n\t\t"betray":\n\t\t\treturn "turning on the nearest body"'
	)
	assert_array(_texts(returned)).is_equal(["turning on the nearest body"])
	assert_array(retired_hits(returned[0]["text"], entries)).contains(["body_other"])
	var single := extract_literals("res://run/x.gd", "var s := 'single-quoted oracle text'")
	assert_array(_texts(single)).is_equal(["single-quoted oracle text"])
	assert_array(retired_hits(single[0]["text"], entries)).contains(["oracle"])
	var escaped := extract_literals("res://run/x.gd", 'var s := "say \\"oracle\\" now"')
	assert_array(_texts(escaped)).is_equal(['say "oracle" now'])
	(
		assert_array(_texts(extract_literals("res://run/x.gd", 'var p := "%s.pattern" % where')))
		. is_empty()
	)
	(
		assert_array(_texts(extract_literals("res://ui/x.gd", 'var d := doc.get("pattern", {})')))
		. is_empty()
	)


func test_extractor_skips_comments_log_sinks_paths_and_key_positions() -> void:
	for source: String in [
		"# the oracle is a comment",
		"var x := 1  # the oracle trails a line",
		'print("the oracle says hi")',
		'push_error("the oracle failed")',
		'push_warning("the oracle failed")',
		'assert(ok, "the oracle failed")',
		'var p := "res://oracle/the oracle.gd"',
		'var p := "user://the oracle save"',
		'var p := "data/the-oracle.json"',
		'var p := "oracle/map"',
		'var p := "oracle.json"',
		'var v := d["oracle waits"]',
		'var v := d[idx + "oracle waits"]',
		'var v := d["oracle waits" + idx]',
		'var k := {"oracle waits": 1}',
		'var n := &"oracle"',
	]:
		for path: String in ["res://ui/x.gd", "res://run/x.gd"]:
			(
				assert_array(_texts(extract_literals(path, source)))
				. override_failure_message("%s  [%s]" % [source, path])
				. is_empty()
			)
	var id_source := 'var id := "oracle"'
	assert_array(_texts(extract_literals("res://run/x.gd", id_source))).is_empty()
	assert_array(_texts(extract_literals("res://ui/x.gd", id_source))).is_equal(["oracle"])
	var array_source := 'const L := ["first line", "the oracle waits"]'
	assert_array(_texts(extract_literals("res://run/x.gd", array_source))).is_equal(
		["first line", "the oracle waits"]
	)


func test_extractor_skips_docstrings_and_multiline_log_calls() -> void:
	var docstring := (
		"func f() -> void:\n\t"
		+ TRIPLE
		+ '\n\tshe said "the oracle speaks here" twice\n\t'
		+ TRIPLE
		+ "\n\tpass"
	)
	assert_array(_texts(extract_literals("res://ui/x.gd", docstring))).is_empty()
	var multiline := 'push_warning(\n\t"line one ",\n\t"the oracle is late"\n)\nvar s := "a fine line"'
	assert_array(_texts(extract_literals("res://ui/x.gd", multiline))).is_equal(["a fine line"])


func test_data_file_is_well_formed() -> void:
	var data := _data()
	var keys := data.keys()
	keys.sort()
	var expected := ["allow_files", "clash_words", "known_violations", "rank_words", "retired"]
	if data.has("_comment"):
		expected.push_front("_comment")
		assert_bool(data["_comment"] is String).is_true()
	assert_array(keys).is_equal(expected)
	var seen: Array[String] = []
	for entry: Dictionary in data["retired"]:
		for field: String in RETIRED_FIELDS:
			(
				assert_bool(entry.has(field))
				. override_failure_message(
					"retired entry %s lacks %s" % [entry.get("id", "?"), field]
				)
				. is_true()
			)
		(
			assert_bool(entry.has("word") != entry.has("pattern"))
			. override_failure_message(
				"retired entry %s needs exactly one of word, pattern" % entry["id"]
			)
			. is_true()
		)
		(
			assert_bool(regex_for(entry).is_valid())
			. override_failure_message("%s does not compile" % entry["id"])
			. is_true()
		)
		(
			assert_bool(seen.has(entry["id"]))
			. override_failure_message("duplicate retired id %s" % entry["id"])
			. is_false()
		)
		seen.append(entry["id"])
	(
		assert_bool(_allow_list_is_approved(data["allow_files"]))
		. override_failure_message(
			"allow_files must contain exactly the approved card and persona files"
		)
		. is_true()
	)
	for row: Dictionary in data["allow_files"]:
		assert_bool(row.has("path") and row.has("kind") and row.has("reason")).is_true()
		(
			assert_bool(ALLOW_KINDS.has(row["kind"]))
			. override_failure_message("%s: kind is card or persona" % row["path"])
			. is_true()
		)
		assert_str(row["reason"]).is_not_empty()
	var rows: Array[String] = []
	for row: Dictionary in data["known_violations"]:
		assert_bool(row.has("file") and row.has("id") and row.has("count")).is_true()
		assert_bool(int(row["count"]) == row["count"] and int(row["count"]) > 0).is_true()
		var key := "%s|%s" % [row["file"], row["id"]]
		assert_bool(rows.has(key)).override_failure_message("duplicate row %s" % key).is_false()
		rows.append(key)


func test_allow_list_rejects_an_extra_file() -> void:
	var rows: Array = _data()["allow_files"].duplicate(true)
	(
		rows
		. append(
			{
				"path": "res://ui/bottom_screen.gd",
				"kind": "card",
				"reason": "regression case",
			}
		)
	)
	assert_bool(_allow_list_is_approved(rows)).is_false()


func test_each_retired_entrys_example_is_flagged_by_its_own_pattern() -> void:
	for entry: Dictionary in _data()["retired"]:
		(
			assert_array(retired_hits(entry["example"], [entry]))
			. override_failure_message(
				"the example of %s is not flagged by its own pattern" % entry["id"]
			)
			. is_equal([entry["id"]])
		)


func test_every_allow_listed_file_exists_and_carries_a_reason() -> void:
	for row: Dictionary in _data()["allow_files"]:
		(
			assert_bool(FileAccess.file_exists(row["path"]))
			. override_failure_message("allow-listed file is gone: %s" % row["path"])
			. is_true()
		)
		assert_str(String(row["reason"]).strip_edges()).is_not_empty()


func test_no_player_facing_string_uses_a_retired_word() -> void:
	var data := _data()
	var observed := observed_hits(data)
	var baseline := baseline_counts(data)
	var problems: Array[String] = []
	var keys: Array = observed.keys()
	keys.sort()
	for key: String in keys:
		var hits: Array = observed[key]
		var allowed: int = baseline.get(key, 0)
		if hits.size() == allowed:
			continue
		var parts := key.split("|")
		(
			problems
			. append(
				(
					(
						"%s uses the retired word `%s` %d time(s); the baseline allows %d."
						+ ' Row: {"file": "%s", "id": "%s", "count": %d}\n    %s'
					)
					% [
						parts[0],
						parts[1],
						hits.size(),
						allowed,
						parts[0],
						parts[1],
						hits.size(),
						"\n    ".join(hits),
					]
				)
			)
		)
	var stale: Array = baseline.keys()
	stale.sort()
	for key: String in stale:
		if not observed.has(key):
			problems.append("%s no longer occurs: fixed, unlist it." % key.replace("|", " / "))
	(
		assert_array(problems)
		. override_failure_message(
			(
				(
					"D-PLAIN (RFC 0018): a screen says a retired word, or a baselined string changed."
					+ " Use the plain word from docs/glossary.md. A change that rewords a baselined"
					+ " string must edit game/tests/fixtures/plain_words.json in the same change:\n%s"
				)
				% "\n".join(problems)
			)
		)
		. is_empty()
	)


func test_known_violations_only_name_files_and_ids_that_exist() -> void:
	var data := _data()
	var ids: Array[String] = []
	for entry: Dictionary in data["retired"]:
		ids.append(entry["id"])
	var allowed: Array[String] = []
	for row: Dictionary in data["allow_files"]:
		allowed.append(row["path"])
	for row: Dictionary in data["known_violations"]:
		(
			assert_bool(FileAccess.file_exists(row["file"]))
			. override_failure_message("baseline names a missing file: %s" % row["file"])
			. is_true()
		)
		(
			assert_bool(ids.has(row["id"]))
			. override_failure_message("baseline names an unknown id: %s" % row["id"])
			. is_true()
		)
		(
			assert_bool(allowed.has(row["file"]))
			. override_failure_message("%s is allow-listed; it needs no baseline row" % row["file"])
			. is_false()
		)


func test_glossary_lists_every_retired_word() -> void:
	var section := section_text(_glossary(), RETIRED_HEADING)
	assert_str(section).override_failure_message("no '%s' section" % RETIRED_HEADING).is_not_empty()
	var listed: Array[String] = []
	for table: Dictionary in glossary_tables(section):
		for row: Array in table["rows"]:
			var match_found := _code_span.search(row[0])
			(
				assert_object(match_found)
				. override_failure_message("cell 1 is not a code span: %s" % row[0])
				. is_not_null()
			)
			listed.append(match_found.get_string(1))
	var wanted: Array[String] = []
	for entry: Dictionary in _data()["retired"]:
		wanted.append(entry["id"])
	listed.sort()
	wanted.sort()
	(
		assert_array(listed)
		. override_failure_message(
			"docs/glossary.md '%s' must list exactly the retired ids" % RETIRED_HEADING
		)
		. is_equal(wanted)
	)


func test_every_say_cell_avoids_every_retired_pattern() -> void:
	var entries: Array = _data()["retired"]
	var cells: Array[String] = []
	for table: Dictionary in glossary_tables(_glossary()):
		var header: Array = table["header"]
		for column: int in header.size():
			if header[column] != SAY_HEADER:
				continue
			for row: Array in table["rows"]:
				if column < row.size():
					cells.append(row[column])
	assert_int(cells.size()).override_failure_message("no Say cell was read").is_greater(10)
	for cell: String in cells:
		(
			assert_array(retired_hits(cell, entries))
			. override_failure_message("the glossary says a retired word: %s" % cell)
			. is_empty()
		)
		(
			assert_bool(cell.to_lower().contains("oracle"))
			. override_failure_message("a Say cell names an agent: %s" % cell)
			. is_false()
		)


## The clash's words (RFC 0020 B4) are listed in the data file, said by the code and
## held by the glossary, all three alike.
func test_the_clash_words_match_the_screens_and_the_glossary() -> void:
	var data := _data()
	var spoken := ClashWords.WORDS.duplicate()
	for reaction: String in Clash.REACTIONS:
		spoken["lean_" + reaction] = WeaknessReadout.lean_text_for(reaction)
	spoken["opening"] = StatusReadout.NAMES["opening"]["name"]
	assert_dict(data.get("clash_words", {})).is_equal(spoken)
	_assert_the_glossary_says(spoken.values(), data["retired"])


## A rank's word and the word for each thing its points buy (RFC 0021 B4), held the same
## way, with one for every spend and every rank a floor may write but the plain grunt.
func test_the_rank_words_match_the_screens_and_the_glossary() -> void:
	var data := _data()
	var spoken := RankLook.RANK_WORDS.duplicate()
	spoken.merge(RankLook.SPEND_WORDS)
	assert_dict(data.get("rank_words", {})).is_equal(spoken)
	_assert_the_glossary_says(spoken.values(), data["retired"])

	var ranks := ContractFloorChecks.RANK_POINTS.keys()
	ranks.erase("grunt")
	assert_array(RankLook.RANK_WORDS.keys()).contains_exactly_in_any_order(ranks)
	assert_array(RankLook.SPEND_WORDS.keys()).contains_exactly_in_any_order(
		ContractFloorChecks.SPENDS
	)


func test_glossary_table_reader_splits_on_unescaped_pipes_only() -> void:
	var tables := glossary_tables(SAMPLE_TABLES)
	assert_int(tables.size()).is_equal(2)
	assert_array(tables[0]["header"]).is_equal(["id", "Plain word", "Pattern", "Where used"])
	var rows: Array = tables[0]["rows"]
	assert_int(rows.size()).is_equal(2)
	assert_int(rows[0].size()).is_equal(4)
	assert_str(rows[0][2]).is_equal("`\\b(your|this) body\\b`")
	assert_str(rows[1][2]).is_equal("`\\b(a|b) bod(y|ies)\\b`")
	assert_array(tables[1]["header"]).is_equal(["Concept", "Say"])
	assert_int(Array(tables[1]["header"]).find(SAY_HEADER)).is_equal(1)
	assert_array(tables[1]["rows"]).is_equal([["a", "Hello there"]])
	var doc := "## A\n| x |\n|---|\n| 1 |\n## B\n| y |\n|---|\n| 2 |\n### C\n| z |"
	assert_str(section_text(doc, "## A")).contains("1")
	assert_str(section_text(doc, "## A")).not_contains("2")
	assert_str(section_text(doc, "## B")).contains("2")
	assert_str(section_text(doc, "## B")).contains("z")


## The literals of one script that the sweep scans: `{line, text}` each.
func extract_literals(path: String, source: String) -> Array[Dictionary]:
	var scan := LiteralScan.new()
	scan.in_ui = path.begins_with(UI_PREFIX)
	scan.scan(source)
	return scan.found


## The ids of the retired entries that `text` hits. Case-insensitive unless the
## entry says `case_sensitive`.
static func retired_hits(text: String, entries: Array) -> Array[String]:
	var ids: Array[String] = []
	for entry: Dictionary in entries:
		if regex_for(entry).search(text) != null:
			ids.append(String(entry["id"]))
	return ids


## `"file|id"` -> the `file:line: "text"` of each hit, over every scanned script.
func observed_hits(data: Dictionary) -> Dictionary:
	var allowed: Array[String] = []
	for row: Dictionary in data["allow_files"]:
		allowed.append(row["path"])
	var scripts: Array[String] = []
	SourceSweep.collect_gd_files(ROOT, SKIPPED, scripts)
	var observed := {}
	for file_path: String in scripts:
		if allowed.has(file_path):
			continue
		var source := FileAccess.get_file_as_string(file_path)
		for literal: Dictionary in extract_literals(file_path, source):
			for id: String in retired_hits(literal["text"], data["retired"]):
				var key := "%s|%s" % [file_path, id]
				if not observed.has(key):
					observed[key] = []
				observed[key].append('%s:%d: "%s"' % [file_path, literal["line"], literal["text"]])
	return observed


func baseline_counts(data: Dictionary) -> Dictionary:
	var counts := {}
	for row: Dictionary in data["known_violations"]:
		counts["%s|%s" % [row["file"], row["id"]]] = int(row["count"])
	return counts


## Every one of `words` is a Say cell of the glossary and hits no retired word.
func _assert_the_glossary_says(words: Array, retired: Array) -> void:
	var says := {}
	for table: Dictionary in glossary_tables(_glossary()):
		var column: int = table["header"].find(SAY_HEADER)
		for row: Array in table["rows"]:
			if column >= 0 and column < row.size():
				says[row[column]] = true
	for word: String in words:
		assert_bool(says.has(word)).override_failure_message("no Say cell: %s" % word).is_true()
		assert_array(retired_hits(word, retired)).override_failure_message(word).is_empty()


func _allow_list_is_approved(rows: Array) -> bool:
	var actual := {}
	for row: Dictionary in rows:
		if not row.has("path") or not row.has("kind"):
			return false
		if not APPROVED_ALLOW_FILES.has(row["path"]):
			return false
		if actual.has(row["path"]) or APPROVED_ALLOW_FILES[row["path"]] != row["kind"]:
			return false
		actual[row["path"]] = row["kind"]
	return actual == APPROVED_ALLOW_FILES


## The text under one `## ` heading, up to the next `## ` heading.
static func section_text(doc: String, heading: String) -> String:
	var kept: Array[String] = []
	var inside := false
	for line: String in doc.split("\n"):
		if line.begins_with("## "):
			inside = line.strip_edges() == heading
			continue
		if inside:
			kept.append(line)
	return "\n".join(kept)


## Every Markdown table in `text` as `{header, rows}`. A table is a run of
## lines that start with `|`; the second line is the separator and is skipped.
static func glossary_tables(text: String) -> Array[Dictionary]:
	var tables: Array[Dictionary] = []
	var run: Array = []
	for line: String in text.split("\n"):
		var trimmed := line.strip_edges()
		if trimmed.begins_with("|"):
			run.append(split_cells(trimmed))
			continue
		_close_table(run, tables)
		run = []
	_close_table(run, tables)
	return tables


## The cells of one table row, split on a `|` that is not preceded by a
## backslash. The empty cells the outer pipes make are dropped; `\|` inside a
## cell reads back as `|`.
static func split_cells(row: String) -> Array[String]:
	var cells: Array[String] = []
	var start := 0
	for found: RegExMatch in _pipe.search_all(row):
		cells.append(row.substr(start, found.get_start() - start))
		start = found.get_end()
	cells.append(row.substr(start))
	if not cells.is_empty() and cells[0].strip_edges().is_empty():
		cells.remove_at(0)
	if not cells.is_empty() and cells[-1].strip_edges().is_empty():
		cells.remove_at(cells.size() - 1)
	for index: int in cells.size():
		cells[index] = cells[index].replace("\\|", "|").strip_edges()
	return cells


static func _close_table(run: Array, tables: Array[Dictionary]) -> void:
	if run.size() >= 2:
		tables.append({"header": run[0], "rows": run.slice(2)})


func _texts(literals: Array[Dictionary]) -> Array[String]:
	var texts: Array[String] = []
	for literal: Dictionary in literals:
		texts.append(literal["text"])
	return texts


static func regex_for(entry: Dictionary) -> RegEx:
	var pattern := ""
	if entry.has("word"):
		pattern = "\\b%ss?\\b" % entry["word"]
	else:
		pattern = String(entry["pattern"])
	if not bool(entry.get("case_sensitive", false)):
		pattern = "(?i)" + pattern
	if not _compiled.has(pattern):
		_compiled[pattern] = RegEx.create_from_string(pattern)
	return _compiled[pattern]


func _data() -> Dictionary:
	if not _loaded.is_empty():
		return _loaded
	var data := {"retired": [], "allow_files": [], "known_violations": []}
	var parsed: Variant = null
	if FileAccess.file_exists(DATA_PATH):
		parsed = JSON.parse_string(FileAccess.get_file_as_string(DATA_PATH))
	(
		assert_bool(parsed is Dictionary)
		. override_failure_message("%s is missing or is not a JSON object" % DATA_PATH)
		. is_true()
	)
	if parsed is Dictionary:
		data = parsed
	(
		assert_array(data.get("retired", []))
		. override_failure_message("the retired list is empty; nothing would be swept")
		. is_not_empty()
	)
	if not data.get("retired", []).is_empty():
		_loaded = data
	return data


func _glossary() -> String:
	var root := ProjectSettings.globalize_path("res://").get_base_dir().get_base_dir()
	var path := "%s/docs/glossary.md" % root
	(
		assert_bool(FileAccess.file_exists(path))
		. override_failure_message("docs/glossary.md is missing (%s)" % path)
		. is_true()
	)
	return FileAccess.get_file_as_string(path)


## The retired entries, read with no asserts: the drift suites share this list.
static func retired_entries() -> Array:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(DATA_PATH))
	return parsed["retired"] if parsed is Dictionary else []


## The text of `docs/glossary.md`, read with no asserts (the drift suites read it).
static func glossary_source() -> String:
	var root := ProjectSettings.globalize_path("res://").get_base_dir().get_base_dir()
	return FileAccess.get_file_as_string("%s/docs/glossary.md" % root)
