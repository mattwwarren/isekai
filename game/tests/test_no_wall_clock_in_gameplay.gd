extends GdUnitTestSuite

# D-WALL: no gameplay decision reads the wall clock. A run is a pure function of
# its seed, and a `Time.get_ticks_msec()` deciding anything in play is exactly
# what makes two replays of one seed diverge (#345).
#
# There is no list of permitted files here to keep in step. Every read that is
# allowed to stand — presentation, a round trip's bound, an identity or seed
# source, or a read a later ticket owns — says so at its own call site with a
# `# wall-clock: <reason>` comment on its line or the line above. A new unmarked
# read anywhere under the game fails this sweep the next time it runs.

const ROOT := "res://"
## Third-party code is not ours to mark, and test suites are not gameplay: they
## stamp and back-date wall time to drive the presentation paths that keep it.
const SKIPPED := ["res://addons", "res://tests"]
const CALLS := ["Time.get_ticks_msec(", "Time.get_ticks_usec("]
const MARK_PATTERN := "#\\s*wall-clock:\\s*\\S"

var _mark := RegEx.create_from_string(MARK_PATTERN)


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_every_wall_clock_read_in_the_game_says_why() -> void:
	var offenders: Array[String] = []
	var scripts: Array[String] = []
	_collect(ROOT, scripts)
	for file_path: String in scripts:
		var text := FileAccess.get_file_as_string(file_path)
		for line: int in unmarked_reads(text):
			offenders.append("%s:%d" % [file_path, line])
	(
		assert_array(offenders)
		. override_failure_message(
			(
				(
					"these gameplay lines read the wall clock without a `# wall-clock: <reason>`"
					+ " mark on the line or the one above (D-WALL):\n%s"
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
	_collect(ROOT, scripts)
	assert_int(scripts.size()).is_greater(100)
	assert_bool(scripts.has("res://actors/verb_controller.gd")).is_true()


## The acceptance half: an unmarked read added to a gameplay file fails, and the
## ways a line legitimately carries a read or merely mentions one do not.
func test_an_unmarked_read_fails_and_a_marked_or_mentioned_one_does_not() -> void:
	var added := "func f() -> int:\n\treturn Time.get_ticks_msec() + 5\n"
	assert_array(unmarked_reads(added)).is_equal([2])
	var micro := "var at := Time.get_ticks_usec()\n"
	assert_array(unmarked_reads(micro)).is_equal([1])

	var same_line := "var at := Time.get_ticks_msec()  # wall-clock: presentation\n"
	var line_above := "# wall-clock: round-trip (D-AUTH)\nvar at := Time.get_ticks_msec()\n"
	var doc_mention := "## Compared against `Time.get_ticks_msec()` on one process only.\n"
	var trailing_mention := "var at := 0  # not Time.get_ticks_msec(), see above\n"
	for marked: String in [same_line, line_above, doc_mention, trailing_mention]:
		assert_array(unmarked_reads(marked)).override_failure_message(marked).is_empty()


## A mark needs its reason: the bare tag says nothing a reviewer can check.
func test_a_mark_without_a_reason_does_not_count() -> void:
	var bare := "var at := Time.get_ticks_msec()  # wall-clock:\n"
	assert_array(unmarked_reads(bare)).is_equal([1])


## A `#` inside a string literal is not a comment, so a read after one is still
## a read and a "mark" inside one is not a mark.
func test_a_hash_inside_a_string_is_not_a_comment() -> void:
	var quoted := 'var s := "# wall-clock: presentation" + str(Time.get_ticks_msec())\n'
	assert_array(unmarked_reads(quoted)).is_equal([1])


## One-based line numbers of every unmarked wall-clock read in `text`.
func unmarked_reads(text: String) -> Array[int]:
	var found: Array[int] = []
	var previous_comment := ""
	var lines := text.split("\n")
	for index: int in lines.size():
		var split := _split_comment(lines[index])
		if _reads_wall_clock(split[0]) and not _is_marked(split[1], previous_comment):
			found.append(index + 1)
		previous_comment = split[1]
	return found


func _reads_wall_clock(code: String) -> bool:
	for call: String in CALLS:
		if code.contains(call):
			return true
	return false


func _is_marked(own_comment: String, previous_comment: String) -> bool:
	return _mark.search(own_comment) != null or _mark.search(previous_comment) != null


## `[code, comment]`: everything before the first `#` outside a string literal,
## and everything from it on (empty when the line has none).
func _split_comment(line: String) -> Array[String]:
	var quote := ""
	var index := 0
	while index < line.length():
		var character := line[index]
		if not quote.is_empty():
			if character == "\\":
				index += 1
			elif character == quote:
				quote = ""
		elif character == '"' or character == "'":
			quote = character
		elif character == "#":
			return [line.substr(0, index), line.substr(index)]
		index += 1
	return [line, ""]


func _collect(path: String, found: Array[String]) -> void:
	for skipped: String in SKIPPED:
		if path.begins_with(skipped):
			return
	var dir := DirAccess.open(path)
	if dir == null:
		return
	for file_name: String in dir.get_files():
		if file_name.ends_with(".gd"):
			found.append(path.path_join(file_name))
	for dir_name: String in dir.get_directories():
		_collect(path.path_join(dir_name), found)
