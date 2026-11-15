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
