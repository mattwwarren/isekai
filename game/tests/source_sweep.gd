class_name SourceSweep
extends RefCounted

## The walk the whole-tree source sweeps share: every `.gd` file under a path,
## and one line split into its code and its comment. Not a test suite itself;
## `scripts/game-tests.sh` excludes it. Lives apart from `TestSupport` so that
## file stays under gdlint's `max-file-lines` (#813).


## Every `.gd` file under `path`, appended to `found`, except anything under a
## `skipped` prefix. The whole-tree source sweeps (`test_no_wall_clock_in_gameplay`,
## `test_verb_id_literals`) share this walk.
static func collect_gd_files(path: String, skipped: Array, found: Array[String]) -> void:
	for skipped_path: String in skipped:
		if path.begins_with(skipped_path):
			return
	var dir := DirAccess.open(path)
	if dir == null:
		return
	for file_name: String in dir.get_files():
		if file_name.ends_with(".gd"):
			found.append(path.path_join(file_name))
	for dir_name: String in dir.get_directories():
		collect_gd_files(path.path_join(dir_name), skipped, found)


## Every file under `path` whose name ends with one of `suffixes`, appended to
## `found`. A directory under a `skipped` prefix is not entered, and a file under
## one is not appended, so a skipped file is named by its full path. The same walk
## as `collect_gd_files`, for sweeps over `.tscn`, `.tres` and config files.
static func collect_files_with_suffix(
	path: String, skipped: Array, suffixes: Array, found: Array[String]
) -> void:
	for skipped_path: String in skipped:
		if path.begins_with(skipped_path):
			return
	var dir := DirAccess.open(path)
	if dir == null:
		return
	for file_name: String in dir.get_files():
		var file_path := path.path_join(file_name)
		if _is_skipped(file_path, skipped):
			continue
		for suffix: String in suffixes:
			if file_name.ends_with(suffix):
				found.append(file_path)
				break
	for dir_name: String in dir.get_directories():
		collect_files_with_suffix(path.path_join(dir_name), skipped, suffixes, found)


static func _is_skipped(file_path: String, skipped: Array) -> bool:
	for skipped_path: String in skipped:
		if file_path.begins_with(skipped_path):
			return true
	return false


## `[code, comment]`: everything before the first `#` outside a string literal,
## and everything from it on (empty when the line has none).
static func split_comment(line: String) -> Array[String]:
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


## One-based line numbers whose code half (via `split_comment`, so a comment or a
## `#` after a string never counts) matches `pattern`.
static func code_lines_matching(text: String, pattern: RegEx) -> Array[int]:
	var found: Array[int] = []
	var lines := text.split("\n")
	for index: int in lines.size():
		var code := split_comment(lines[index])[0]
		if pattern.search(code) != null:
			found.append(index + 1)
	return found


## `code` with the contents of every `"..."` or `'...'` literal replaced by
## spaces. The quotes stay and the length is kept, so a column still points at
## the same character; a backslash escape is skipped the way `split_comment`
## skips it.
static func blank_strings(code: String) -> String:
	var out := ""
	var quote := ""
	var index := 0
	while index < code.length():
		var character := code[index]
		if not quote.is_empty():
			if character == "\\" and index + 1 < code.length():
				out += "  "
				index += 2
				continue
			if character == quote:
				quote = ""
				out += character
			else:
				out += " "
		else:
			if character == '"' or character == "'":
				quote = character
			out += character
		index += 1
	return out


## Every call to `callee` in `text`, as `{"line": int, "args": Array[String]}`
## with a one-based line and the trimmed top-level arguments. Comments are cut
## and string contents blanked first, so neither is ever read as code or as an
## argument. A match is `callee(` not preceded by a word character, so `_label`
## never matches inside `_title_label(`; a method call such as
## `button.add_theme_font_size_override(` still matches. The walk
## counts `(`, `[` and `{` to the balancing `)`, so a call may span lines and a
## nested call stays inside one argument.
static func calls(text: String, callee: String) -> Array[Dictionary]:
	var code_lines: Array[String] = []
	for line: String in text.split("\n"):
		code_lines.append(blank_strings(split_comment(line)[0]))
	var code := "\n".join(code_lines)
	var pattern := RegEx.create_from_string("(?<!\\w)" + callee + "\\(")
	var found: Array[Dictionary] = []
	for hit: RegExMatch in pattern.search_all(code):
		var args: Array[String] = []
		var depth := 0
		var start := hit.get_end()
		var index := start
		while index < code.length():
			var character := code[index]
			if character in ["(", "[", "{"]:
				depth += 1
			elif character in [")", "]", "}"]:
				if depth == 0:
					break
				depth -= 1
			elif character == "," and depth == 0:
				args.append(code.substr(start, index - start).strip_edges())
				start = index + 1
			index += 1
		var last := code.substr(start, index - start).strip_edges()
		if not last.is_empty() or not args.is_empty():
			args.append(last)
		if not args.is_empty() and args[-1].is_empty():
			args.pop_back()
		var line := code.substr(0, hit.get_start()).count("\n") + 1
		found.append({"line": line, "args": args})
	return found
