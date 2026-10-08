extends GdUnitTestSuite

## Which launch remembers (RFC 0010 D-MEMORY (proposed; ARCHITECTURE.md entry
## pending #538), B3): `GameBootstrap` arms a `LocalRecord` only on a real
## offline listen-server launch, or wherever `--local-record=<path>` names a file
## offline, and `--fresh-record` clears a valid record once per process. Every
## booted case here names its own file under gdUnit4's `user://tmp`, so the real
## `user://local_record.json` is never read or written.

const _PLAIN := LocalRecord.DEFAULT_PATH

var _net: TestSupport.NetLoopback
var _bootstrap: GameBootstrap
var _dir := ""
var _path := ""


func before_test() -> void:
	EventSink.clear()
	GameBootstrap.fresh_record_applied = false
	_dir = create_temp_dir("local_record_boot")
	_path = _dir.path_join("record.json")
	_net = TestSupport.NetLoopback.new(get_tree())


func after_test() -> void:
	# Freed before `_net.teardown()`, for the reason `test_game_bootstrap_listen.gd`
	# gives: the booted game spawned a replicated body.
	_free_bootstrap()
	_net.teardown()
	GameBootstrap.fresh_record_applied = false
	EventSink.clear()
	clean_temp_dir()
	TestSupport.assert_input_flag_clear(self)


func test_the_parser_defaults_remember_nothing_extra() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray([]))

	assert_bool(parsed["fresh_record"]).is_false()
	assert_str(parsed["record_path"]).is_equal("")


func test_the_parser_reads_both_record_flags() -> void:
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray(["--fresh-record", "--local-record=/tmp/r.json", "--seed=42"])
	)

	assert_bool(parsed["fresh_record"]).is_true()
	assert_str(parsed["record_path"]).is_equal("/tmp/r.json")
	assert_int(parsed["run_seed"]).is_equal(42)
	assert_str(parsed["oracle"]).is_equal("")


func test_a_plain_listen_server_launch_remembers_in_the_default_file() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray([]))

	assert_str(GameBootstrap.local_record_path(parsed, false, false)).is_equal(_PLAIN)
	var playground := GameBootstrap.parse_launch_mode(
		PackedStringArray(["--max-stats", "--floor=3", "--seed=42", "--skip-intro"])
	)
	assert_str(GameBootstrap.local_record_path(playground, false, false)).is_equal(_PLAIN)


func test_launches_that_never_remember_by_default() -> void:
	var cases := {
		"oracle": ["--oracle=http://127.0.0.1:8000"],
		"connect": ["--connect=127.0.0.1:7777"],
		"server": ["--server"],
		"bot": ["--bot=full-run"],
		"server bot": ["--server", "--port=0", "--bot=full-run"],
	}
	for label: String in cases:
		var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(cases[label]))
		(
			assert_str(GameBootstrap.local_record_path(parsed, false, false))
			. override_failure_message(label)
			. is_equal("")
		)
	var plain := GameBootstrap.parse_launch_mode(PackedStringArray([]))
	assert_str(GameBootstrap.local_record_path(plain, true, false)).is_equal("")
	assert_str(GameBootstrap.local_record_path(plain, false, true)).is_equal("")


func test_an_explicit_path_wins_offline_but_never_under_the_oracle() -> void:
	var explicit := "--local-record=/tmp/isekai-record.json"
	for args: Array in [[explicit], [explicit, "--bot=full-run"], [explicit, "--server"]]:
		var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(args))
		assert_str(GameBootstrap.local_record_path(parsed, true, true)).is_equal(
			"/tmp/isekai-record.json"
		)
	for args: Array in [
		[explicit, "--oracle=http://127.0.0.1:8000"], [explicit, "--connect=127.0.0.1:7777"]
	]:
		var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(args))
		assert_str(GameBootstrap.local_record_path(parsed, false, false)).is_equal("")


func test_a_booted_test_game_is_unarmed_and_null() -> void:
	_bootstrap = TestSupport.boot_game(self, _net.server_root)

	assert_object(_bootstrap.arena.floor_loader.local_record).is_null()


func test_fresh_with_no_path_is_ignored() -> void:
	_bootstrap = TestSupport.boot_game(
		self, _net.server_root, 0, PackedStringArray(["--fresh-record"])
	)

	assert_object(_bootstrap.arena.floor_loader.local_record).is_null()
	assert_bool(GameBootstrap.fresh_record_applied).is_false()


func test_an_explicit_path_arms_the_record_and_reads_its_rotation() -> void:
	assert_bool(_seeded(2).save()).is_true()

	_bootstrap = TestSupport.boot_game(
		self, _net.server_root, 0, PackedStringArray([_record_flag()])
	)

	var record := _bootstrap.arena.floor_loader.local_record
	assert_object(record).is_not_null()
	assert_bool(record.is_armed()).is_true()
	assert_str(record.path).is_equal(_path)
	assert_int(record.rotation).is_equal(2)


func test_fresh_with_a_path_removes_a_valid_record() -> void:
	assert_bool(_seeded(2).save()).is_true()

	_bootstrap = TestSupport.boot_game(
		self, _net.server_root, 0, PackedStringArray([_record_flag(), "--fresh-record"])
	)

	var record := _bootstrap.arena.floor_loader.local_record
	assert_bool(record.is_armed()).is_true()
	assert_int(record.rotation).is_equal(0)
	assert_bool(FileAccess.file_exists(_path)).is_false()
	assert_bool(GameBootstrap.fresh_record_applied).is_true()


func test_fresh_leaves_a_file_that_is_not_a_record_alone() -> void:
	var prose := "These are my notes, not a record."
	var file := FileAccess.open(_path, FileAccess.WRITE)
	file.store_string(prose)
	file.close()

	_bootstrap = TestSupport.boot_game(
		self, _net.server_root, 0, PackedStringArray([_record_flag(), "--fresh-record"])
	)

	var record := _bootstrap.arena.floor_loader.local_record
	assert_bool(record.is_armed()).is_true()
	assert_int(record.rotation).is_equal(0)
	assert_bool(FileAccess.file_exists(_path)).is_true()
	assert_str(FileAccess.get_file_as_string(_path)).is_equal(prose)


## The in-game restart reloads the scene in the same process, so a second
## `_ready` with the same flags must not delete what a death just wrote.
func test_fresh_applies_once_per_process() -> void:
	var args := PackedStringArray([_record_flag(), "--fresh-record"])
	_bootstrap = TestSupport.boot_game(self, _net.server_root, 0, args)
	assert_int(_bootstrap.arena.floor_loader.local_record.rotation).is_equal(0)
	assert_bool(_seeded(1).save()).is_true()
	_free_bootstrap()

	_bootstrap = TestSupport.boot_game(self, _net.server_root, 0, args)

	assert_bool(FileAccess.file_exists(_path)).is_true()
	assert_int(_bootstrap.arena.floor_loader.local_record.rotation).is_equal(1)


func _record_flag() -> String:
	return "--local-record=%s" % _path


func _seeded(rotation: int) -> LocalRecord:
	return LocalRecord.from_dict(
		{"rotation": rotation, "record": {"deepest": 3, "floors": {}, "rites": []}}, _path
	)


func _free_bootstrap() -> void:
	if is_instance_valid(_bootstrap):
		_bootstrap.free()
	_bootstrap = null
