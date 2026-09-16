extends GdUnitTestSuite

# B4 renamed the pool, and the acceptance criterion is total: no game script,
# scene or resource names the old one. A sweep rather than a one-time grep,
# because the rename is only half the ticket — the other half is that it stays
# renamed.

const ROOT := "res://"
const EXTENSIONS := [".gd", ".tscn", ".tres", ".cfg", ".godot"]
## Third-party code is not ours to rename, and this suite names the old word
## itself in order to look for it.
const SKIPPED := ["res://addons", "res://tests/test_pool_naming_sweep.gd"]
const LEGACY_POOL_NAME := "stamina"


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_no_game_file_still_names_the_old_pool() -> void:
	var offenders: Array[String] = []
	_sweep(ROOT, offenders)
	(
		assert_array(offenders)
		. override_failure_message(
			"these files still name the pool B4 renamed: %s" % ", ".join(offenders)
		)
		. is_empty()
	)


## Proves the sweep can actually fail — a walker that silently visited nothing
## would pass the test above for the wrong reason.
func test_the_sweep_actually_reads_files() -> void:
	var visited: Array[String] = []
	_collect(ROOT, visited)
	assert_int(visited.size()).is_greater(100)


func _sweep(path: String, offenders: Array[String]) -> void:
	var candidates: Array[String] = []
	_collect(path, candidates)
	for file_path in candidates:
		var text := FileAccess.get_file_as_string(file_path)
		if text.to_lower().contains(LEGACY_POOL_NAME):
			offenders.append(file_path)


func _collect(path: String, found: Array[String]) -> void:
	for skipped: String in SKIPPED:
		if path.begins_with(skipped):
			return
	var dir := DirAccess.open(path)
	if dir == null:
		return
	for file_name in dir.get_files():
		var file_path := path.path_join(file_name)
		if _is_swept(file_path):
			found.append(file_path)
	for dir_name in dir.get_directories():
		_collect(path.path_join(dir_name), found)


func _is_swept(file_path: String) -> bool:
	for skipped: String in SKIPPED:
		if file_path.begins_with(skipped):
			return false
	for extension: String in EXTENSIONS:
		if file_path.ends_with(extension):
			return true
	return false
