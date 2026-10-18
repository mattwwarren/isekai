extends GdUnitTestSuite

## The offline mirror's memory (RFC 0010 D-MEMORY, B3):
## `LocalRecord` keeps the last wiped run in one
## `user://` file, folded the way the oracle's `run_record` folds it. Every file
## here lives under gdUnit4's `user://tmp`; the real `user://local_record.json`
## is only ever looked at, never written.

const _VESS := "persona:world-1:4:1"
const _ORENI := "persona:world-1:4:0"
const _TEMP_SUFFIX := ".tmp"

var _dir := ""
var _path := ""


func before_test() -> void:
	_dir = create_temp_dir("local_record")
	_path = _dir.path_join("record.json")


func after_test() -> void:
	clean_temp_dir()
	TestSupport.assert_input_flag_clear(self)


func test_the_bounds_mirror_the_oracle_record() -> void:
	assert_int(LocalRecord.VERSION).is_equal(1)
	assert_int(LocalRecord.MAX_RITES).is_equal(64)
	assert_int(LocalRecord.MAX_KILLED_PER_FLOOR).is_equal(32)
	assert_int(LocalRecord.MAX_KILLED_TOTAL).is_equal(128)
	assert_int(LocalRecord.MAX_KILLERS).is_equal(4)
	assert_int(LocalRecord.MAX_RECORD_CHARS).is_equal(192_000)
	assert_int(LocalRecord.ID_MAX_LEN).is_equal(80)
	assert_int(LocalRecord.NAME_MAX_LEN).is_equal(40)
	assert_str(LocalRecord.DEFAULT_PATH).is_equal("user://local_record.json")


func test_deepest_max_is_the_offline_cap() -> void:
	assert_int(LocalRecord.DEEPEST_MAX).is_equal(10)
	assert_int(LocalRecord.DEEPEST_MAX).is_equal(FloorLoader.LOCAL_GENERATED_FLOOR_MAX)


func test_a_death_run_round_trips_through_the_file() -> void:
	var record := LocalRecord.open(_path)
	record.note_death(2, _VESS, "Vess", LocalRecord.KILLER_PLAYER)
	record.note_kept(["Answering Step"])

	assert_bool(record.close_run(3, LocalRecord.REASON_DEATH)).is_true()

	var reread := LocalRecord.open(_path)
	assert_int(reread.rotation).is_equal(1)
	var expected := {
		"deepest": 3,
		"floors": {"2": {"killed": {_VESS: {"name": "Vess", "killers": ["player"]}}}},
		"rites": ["Answering Step"],
	}
	assert_str(JSON.stringify(reread.previous)).is_equal(JSON.stringify(expected))


func test_the_rotation_turns_only_across_a_reopen() -> void:
	var record := LocalRecord.open(_path)
	record.note_death(1, _ORENI, "Oreni", LocalRecord.KILLER_ENEMY)
	assert_bool(record.close_run(1, LocalRecord.REASON_DEATH)).is_true()
	record.note_death(2, _VESS, "Vess", LocalRecord.KILLER_ENEMY)
	assert_bool(record.close_run(2, LocalRecord.REASON_DEATH)).is_true()

	# The same instance writes its open-time rotation plus one, twice over.
	assert_int(record.rotation).is_equal(0)
	assert_int(LocalRecord.open(_path).rotation).is_equal(1)

	var second := LocalRecord.open(_path)
	second.note_death(4, _ORENI, "Oreni", LocalRecord.KILLER_NPC)
	assert_bool(second.close_run(4, LocalRecord.REASON_DEATH)).is_true()
	var third := LocalRecord.open(_path)
	assert_int(third.rotation).is_equal(2)
	# Replaced, not merged: only the last run's fold remains.
	assert_int(third.previous["deepest"]).is_equal(4)
	assert_array((third.previous["floors"] as Dictionary).keys()).is_equal(["4"])


func test_any_close_clears_the_noted_run() -> void:
	var record := LocalRecord.open(_path)
	record.note_death(2, _VESS, "Vess", LocalRecord.KILLER_PLAYER)

	assert_bool(record.close_run(2, LocalRecord.REASON_RETURNED)).is_false()
	assert_bool(FileAccess.file_exists(_path)).is_false()

	assert_bool(record.close_run(3, LocalRecord.REASON_DEATH)).is_true()
	var reread := LocalRecord.open(_path)
	assert_dict(reread.previous["floors"]).is_empty()


func test_a_returned_or_abandoned_close_writes_nothing() -> void:
	var record := LocalRecord.open(_path)
	record.note_death(2, _VESS, "Vess", LocalRecord.KILLER_PLAYER)
	assert_bool(record.close_run(2, LocalRecord.REASON_RETURNED)).is_false()
	assert_bool(record.close_run(2, "abandoned")).is_false()
	assert_bool(FileAccess.file_exists(_path)).is_false()


func test_a_missing_file_reads_as_rotation_zero() -> void:
	var record := LocalRecord.open(_path)
	assert_int(record.rotation).is_equal(0)
	assert_bool(record.is_armed()).is_true()
	assert_bool(record.foreign).is_false()
	assert_bool(FileAccess.file_exists(_path)).is_false()


func test_an_unreadable_file_reads_as_rotation_zero() -> void:
	var good_record := {"deepest": 3, "floors": {}, "rites": []}
	var oversize := (
		JSON
		. stringify(
			{
				"version": 1,
				"rotation": 4,
				"record": good_record,
				"pad": "x".repeat(LocalRecord.MAX_RECORD_CHARS),
			}
		)
	)
	var cases := {
		"garbage": "not json at all {",
		"array": "[1, 2, 3]",
		"wrong version": JSON.stringify({"version": 2, "rotation": 4, "record": good_record}),
		"no version": JSON.stringify({"rotation": 4, "record": good_record}),
		"negative rotation": JSON.stringify({"version": 1, "rotation": -1, "record": good_record}),
		"text rotation": JSON.stringify({"version": 1, "rotation": "4", "record": good_record}),
		"fractional rotation":
		JSON.stringify({"version": 1, "rotation": 1.5, "record": good_record}),
		"text deepest":
		JSON.stringify(
			{"version": 1, "rotation": 4, "record": {"deepest": "x", "floors": {}, "rites": []}}
		),
		"record not an object": JSON.stringify({"version": 1, "rotation": 4, "record": []}),
		"oversize": oversize,
	}
	for label: String in cases:
		_write_text(_path, cases[label])
		var record := LocalRecord.open(_path)
		assert_int(record.rotation).override_failure_message(label).is_equal(0)
		assert_int(record.previous["deepest"]).override_failure_message(label).is_equal(0)
		assert_bool(record.foreign).override_failure_message(label).is_true()


func test_a_write_with_no_parent_directory_fails_without_raising() -> void:
	var record := LocalRecord.open(_dir.path_join("missing/record.json"))
	record.note_death(2, _VESS, "Vess", LocalRecord.KILLER_PLAYER)

	assert_bool(record.close_run(2, LocalRecord.REASON_DEATH)).is_false()
	assert_bool(FileAccess.file_exists(_dir.path_join("missing/record.json"))).is_false()
	(
		assert_bool(FileAccess.file_exists(_dir.path_join("missing/record.json" + _TEMP_SUFFIX)))
		. is_false()
	)


func test_deepest_is_clamped_on_write_and_on_read() -> void:
	var record := LocalRecord.open(_path)
	assert_bool(record.close_run(15, LocalRecord.REASON_DEATH)).is_true()
	assert_int(LocalRecord.open(_path).previous["deepest"]).is_equal(10)

	_write_text(
		_path,
		JSON.stringify(
			{"version": 1, "rotation": 1, "record": {"deepest": 99, "floors": {}, "rites": []}}
		)
	)
	var hand_edited := LocalRecord.open(_path)
	assert_int(hand_edited.rotation).is_equal(1)
	assert_int(hand_edited.previous["deepest"]).is_equal(10)


func test_one_floor_keeps_the_smallest_thirty_two_deaths() -> void:
	var record := LocalRecord.open(_path)
	var ids: Array[String] = []
	for index in 40:
		ids.append("persona:p:%02d" % (39 - index))
	for id in ids:
		record.note_death(1, id, "Name", LocalRecord.KILLER_ENEMY)
	record.close_run(1, LocalRecord.REASON_DEATH)

	var killed: Dictionary = LocalRecord.open(_path).previous["floors"]["1"]["killed"]
	assert_int(killed.size()).is_equal(LocalRecord.MAX_KILLED_PER_FLOOR)
	var kept := killed.keys()
	kept.sort()
	assert_str(kept[0]).is_equal("persona:p:00")
	assert_str(kept[-1]).is_equal("persona:p:31")


func test_the_whole_run_keeps_the_smallest_hundred_and_twenty_eight_deaths() -> void:
	var record := LocalRecord.open(_path)
	for index in 200:
		var floor := 10 - (index % 11)
		record.note_death(floor, "persona:p:%03d" % index, "Name", LocalRecord.KILLER_ENEMY)
	record.close_run(10, LocalRecord.REASON_DEATH)

	var floors: Dictionary = LocalRecord.open(_path).previous["floors"]
	var pairs: Array = []
	for key: String in floors:
		for id: String in floors[key]["killed"]:
			pairs.append([int(key), id])
	assert_int(pairs.size()).is_equal(LocalRecord.MAX_KILLED_TOTAL)

	var every: Array = []
	for index in 200:
		every.append([10 - (index % 11), "persona:p:%03d" % index])
	every.sort_custom(_pair_less)
	pairs.sort_custom(_pair_less)
	assert_array(pairs).is_equal(every.slice(0, LocalRecord.MAX_KILLED_TOTAL))


func test_the_run_keeps_the_smallest_sixty_four_rites() -> void:
	var record := LocalRecord.open(_path)
	var names: Array = []
	for index in 100:
		names.append("Rite %03d" % (99 - index))
	record.note_kept(names)
	record.close_run(1, LocalRecord.REASON_DEATH)

	var rites: Array = LocalRecord.open(_path).previous["rites"]
	assert_int(rites.size()).is_equal(LocalRecord.MAX_RITES)
	assert_str(rites[0]).is_equal("Rite 000")
	assert_str(rites[-1]).is_equal("Rite 063")


func test_killers_are_sorted_unique_and_capped() -> void:
	var record := LocalRecord.open(_path)
	for kind in ["enemy", "player", "npc", "enemy", "player"]:
		record.note_death(2, _VESS, "Vess", kind)
	record.close_run(2, LocalRecord.REASON_DEATH)

	var entry: Dictionary = LocalRecord.open(_path).previous["floors"]["2"]["killed"][_VESS]
	assert_array(entry["killers"]).is_equal(["enemy", "npc", "player"])
	assert_bool((entry["killers"] as Array).size() <= LocalRecord.MAX_KILLERS).is_true()


func test_two_notes_of_one_persona_keep_the_smaller_name() -> void:
	var record := LocalRecord.open(_path)
	record.note_death(2, _VESS, "Vessa", LocalRecord.KILLER_ENEMY)
	record.note_death(2, _VESS, "Vess", LocalRecord.KILLER_PLAYER)
	record.close_run(2, LocalRecord.REASON_DEATH)

	var entry: Dictionary = LocalRecord.open(_path).previous["floors"]["2"]["killed"][_VESS]
	assert_str(entry["name"]).is_equal("Vess")
	assert_array(entry["killers"]).is_equal(["enemy", "player"])


func test_ids_and_names_are_clipped() -> void:
	var record := LocalRecord.open(_path)
	var long_id := "persona:" + "i".repeat(120)
	record.note_death(2, long_id, "N".repeat(60), LocalRecord.KILLER_ENEMY)
	record.note_kept(["R".repeat(60)])
	record.close_run(2, LocalRecord.REASON_DEATH)

	var previous := LocalRecord.open(_path).previous
	var killed: Dictionary = previous["floors"]["2"]["killed"]
	var id: String = killed.keys()[0]
	assert_int(id.length()).is_equal(LocalRecord.ID_MAX_LEN)
	assert_int(String(killed[id]["name"]).length()).is_equal(LocalRecord.NAME_MAX_LEN)
	assert_int(String(previous["rites"][0]).length()).is_equal(LocalRecord.NAME_MAX_LEN)


func test_a_death_with_no_name_is_not_noted() -> void:
	var record := LocalRecord.open(_path)
	record.note_death(2, _VESS, "", LocalRecord.KILLER_PLAYER)
	record.close_run(2, LocalRecord.REASON_DEATH)

	assert_dict(LocalRecord.open(_path).previous["floors"]).is_empty()


func test_the_worst_case_record_stays_under_the_size_bound() -> void:
	var record := LocalRecord.open(_path)
	for index in LocalRecord.MAX_KILLED_TOTAL:
		var id := ("persona:%03d:" % index) + "x".repeat(LocalRecord.ID_MAX_LEN)
		for kind in ["enemy", "npc", "player", "enemy"]:
			record.note_death(index % 11, id, "N".repeat(LocalRecord.NAME_MAX_LEN), kind)
	var names: Array = []
	for index in LocalRecord.MAX_RITES:
		names.append(("%03d" % index) + "R".repeat(LocalRecord.NAME_MAX_LEN))
	record.note_kept(names)
	assert_bool(record.close_run(10, LocalRecord.REASON_DEATH)).is_true()

	var text := FileAccess.get_file_as_string(_path)
	assert_int(text.length()).is_less_equal(LocalRecord.MAX_RECORD_CHARS)
	var reread := LocalRecord.open(_path)
	assert_int(reread.rotation).is_equal(1)
	var count := 0
	for key: String in reread.previous["floors"]:
		count += (reread.previous["floors"][key]["killed"] as Dictionary).size()
	assert_int(count).is_equal(LocalRecord.MAX_KILLED_TOTAL)
	assert_int((reread.previous["rites"] as Array).size()).is_equal(LocalRecord.MAX_RITES)


func test_an_unarmed_record_writes_nothing() -> void:
	var real_existed := FileAccess.file_exists(LocalRecord.DEFAULT_PATH)
	var real_modified := (
		FileAccess.get_modified_time(LocalRecord.DEFAULT_PATH) if real_existed else 0
	)
	var record := LocalRecord.new("")

	record.note_death(2, _VESS, "Vess", LocalRecord.KILLER_PLAYER)
	record.note_kept(["Answering Step"])

	assert_bool(record.is_armed()).is_false()
	assert_bool(record.close_run(3, LocalRecord.REASON_DEATH)).is_false()
	assert_bool(record.save()).is_false()
	assert_array(DirAccess.get_files_at(_dir)).is_empty()
	assert_bool(FileAccess.file_exists(LocalRecord.DEFAULT_PATH)).is_equal(real_existed)
	if real_existed:
		assert_int(FileAccess.get_modified_time(LocalRecord.DEFAULT_PATH)).is_equal(real_modified)


func test_fresh_clears_a_valid_record() -> void:
	assert_bool(_seed_record(_path, 3).save()).is_true()
	assert_bool(FileAccess.file_exists(_path)).is_true()

	var record := LocalRecord.open(_path, true)

	assert_int(record.rotation).is_equal(0)
	assert_bool(record.foreign).is_false()
	assert_bool(FileAccess.file_exists(_path)).is_false()
	assert_bool(record.is_armed()).is_true()


func test_fresh_clears_a_record_a_death_wrote() -> void:
	var record := LocalRecord.open(_path)
	assert_bool(record.close_run(2, LocalRecord.REASON_DEATH)).is_true()

	assert_int(LocalRecord.open(_path, true).rotation).is_equal(0)
	assert_bool(FileAccess.file_exists(_path)).is_false()


func test_fresh_on_a_missing_file_does_nothing() -> void:
	var record := LocalRecord.open(_path, true)

	assert_int(record.rotation).is_equal(0)
	assert_bool(FileAccess.file_exists(_path)).is_false()


func test_fresh_leaves_a_file_that_is_not_a_record_alone() -> void:
	var cases := {
		"prose": "Dear diary, today I descended.",
		"array": "[1, 2, 3]",
		"no version": JSON.stringify({"rotation": 2, "record": {}}),
		"wrong version": JSON.stringify({"version": 7, "rotation": 2, "record": {}}),
		"oversize": JSON.stringify({"version": 1, "pad": "x".repeat(LocalRecord.MAX_RECORD_CHARS)}),
		"bare version": JSON.stringify({"version": 1}),
		"foreign json with version 1": JSON.stringify({"name": "x", "version": 1, "scripts": {}}),
		"no rotation":
		JSON.stringify({"version": 1, "record": {"deepest": 3, "floors": {}, "rites": []}}),
		"no record": JSON.stringify({"version": 1, "rotation": 2}),
	}
	for label: String in cases:
		var text: String = cases[label]
		_write_text(_path, text)

		var record := LocalRecord.open(_path, true)

		assert_int(record.rotation).override_failure_message(label).is_equal(0)
		assert_bool(record.foreign).override_failure_message(label).is_true()
		assert_bool(FileAccess.file_exists(_path)).override_failure_message(label).is_true()
		assert_str(FileAccess.get_file_as_string(_path)).override_failure_message(label).is_equal(
			text
		)


func test_from_dict_sanitises_as_a_read_does() -> void:
	var record := (
		LocalRecord
		. from_dict(
			{
				"rotation": 2,
				"record":
				{
					"deepest": 99,
					"floors":
					{
						"2":
						{
							"killed":
							{
								_VESS:
								{"name": "N".repeat(60), "killers": ["player", "enemy", "player"]},
								_ORENI: {"name": "", "killers": ["enemy"]},
							}
						}
					},
					"rites": ["Zed", "Answering Step", "Zed"],
				},
			}
		)
	)

	assert_int(record.rotation).is_equal(2)
	assert_bool(record.is_armed()).is_false()
	assert_int(record.previous["deepest"]).is_equal(LocalRecord.DEEPEST_MAX)
	assert_array(record.previous["rites"]).is_equal(["Answering Step", "Zed"])
	var killed: Dictionary = record.previous["floors"]["2"]["killed"]
	assert_array(killed.keys()).is_equal([_VESS])
	assert_int(String(killed[_VESS]["name"]).length()).is_equal(LocalRecord.NAME_MAX_LEN)
	assert_array(killed[_VESS]["killers"]).is_equal(["enemy", "player"])

	var negative := LocalRecord.from_dict({"rotation": -3, "record": {}})
	assert_int(negative.rotation).is_equal(0)


func test_from_dict_then_save_reads_back_the_same_record() -> void:
	var seeded := _seed_record(_path, 3)
	assert_bool(seeded.save()).is_true()

	var reread := LocalRecord.open(_path)
	assert_int(reread.rotation).is_equal(1)
	assert_str(JSON.stringify(reread.previous)).is_equal(JSON.stringify(seeded.previous))


func test_killer_kind_mirrors_the_oracle_labels() -> void:
	assert_str(LocalRecord.killer_kind("player:1")).is_equal(LocalRecord.KILLER_PLAYER)
	assert_str(LocalRecord.killer_kind("npc:persona:world-1:4:0")).is_equal(LocalRecord.KILLER_NPC)
	assert_str(LocalRecord.killer_kind("enemy:room:1:0:0")).is_equal(LocalRecord.KILLER_ENEMY)
	assert_str(LocalRecord.killer_kind("")).is_equal(LocalRecord.KILLER_ENEMY)


## A hazard death (RFC 0012 B10) is attributed `hazard:<type>` and reads as the
## existing `enemy` kind: environmental, unblamed, no new kind.
func test_a_hazard_killer_reads_as_an_enemy() -> void:
	assert_str(LocalRecord.killer_kind("hazard:heat")).is_equal(LocalRecord.KILLER_ENEMY)
	assert_str(LocalRecord.killer_kind("hazard:chill")).is_equal(LocalRecord.KILLER_ENEMY)
	assert_str(LocalRecord.killer_kind(HazardTick.source_id("shock"))).is_equal(
		LocalRecord.KILLER_ENEMY
	)


func test_a_json_file_with_only_a_version_is_not_a_record() -> void:
	_assert_rejected("bare version", JSON.stringify({"version": 1}))
	_assert_rejected(
		"foreign json with version 1",
		JSON.stringify({"name": "not a record", "version": 1, "scripts": {}})
	)


func test_a_record_file_must_carry_rotation_and_record() -> void:
	_assert_rejected("no rotation", _edited(["rotation"], null, true))
	_assert_rejected("no record", _edited(["record"], null, true))


func test_a_record_must_carry_deepest_floors_and_rites() -> void:
	for key: String in ["deepest", "floors", "rites"]:
		_assert_rejected("no " + key, _edited(["record", key], null, true))


func test_a_file_with_an_unknown_key_is_not_a_record() -> void:
	_assert_rejected("top-level extra", _edited(["title"], "not ours"))
	_assert_rejected("record extra", _edited(["record", "note"], "not ours"))


func test_what_a_death_writes_always_reads_as_a_record() -> void:
	var nothing := LocalRecord.open(_path)
	assert_bool(nothing.close_run(0, LocalRecord.REASON_DEATH)).is_true()

	var reread := LocalRecord.open(_path)
	assert_bool(reread.foreign).is_false()
	assert_int(reread.rotation).is_equal(1)
	var cleared := LocalRecord.open(_path, true)
	assert_bool(cleared.foreign).is_false()
	assert_bool(FileAccess.file_exists(_path)).is_false()

	var run := LocalRecord.open(_path)
	run.note_death(2, _VESS, "Vess", LocalRecord.KILLER_PLAYER)
	run.note_kept(["Answering Step"])
	assert_bool(run.close_run(3, LocalRecord.REASON_DEATH)).is_true()

	var populated := LocalRecord.open(_path)
	assert_bool(populated.foreign).is_false()
	assert_int(populated.rotation).is_equal(1)
	assert_int(populated.previous["deepest"]).is_equal(3)
	assert_array(populated.previous["rites"]).is_equal(["Answering Step"])


func test_a_bad_version_rejects_the_file() -> void:
	var cases := {"text": "1", "other number": 2, "fraction": 1.5, "null": null, "array": []}
	for label: String in cases:
		_assert_rejected("version " + label, _edited(["version"], cases[label]))


func test_a_bad_rotation_rejects_the_whole_file() -> void:
	var cases := {
		"negative": -1, "text": "4", "fraction": 1.5, "null": null, "bool": true, "array": []
	}
	for label: String in cases:
		_assert_rejected("rotation " + label, _edited(["rotation"], cases[label]))


func test_a_non_integer_deepest_rejects_the_whole_file() -> void:
	var cases := {"text": "x", "fraction": 1.5, "null": null, "array": []}
	for label: String in cases:
		_assert_rejected("deepest " + label, _edited(["record", "deepest"], cases[label]))


func test_an_out_of_range_deepest_clamps_and_keeps_the_file() -> void:
	var cases := {"negative": [-3, 0], "past the cap": [99, 10], "at the cap": [10, 10]}
	for label: String in cases:
		var row: Array = cases[label]
		var text := _edited(["record", "deepest"], row[0])
		var record := _assert_kept("deepest " + label, text)
		assert_int(record.previous["deepest"]).override_failure_message(label).is_equal(row[1])


func test_a_bad_floors_container_rejects_the_whole_file() -> void:
	var cases := {"array": [], "text": "x", "null": null}
	for label: String in cases:
		_assert_rejected("floors " + label, _edited(["record", "floors"], cases[label]))


func test_a_bad_rites_container_rejects_the_whole_file() -> void:
	var cases := {"object": {}, "text": "x", "null": null}
	for label: String in cases:
		_assert_rejected("rites " + label, _edited(["record", "rites"], cases[label]))


func test_a_malformed_floor_entry_is_dropped_and_the_file_kept() -> void:
	var good_floor: Dictionary = _good_file()["record"]["floors"]["2"]
	var floors := {
		"abc": good_floor,
		"1.5": good_floor,
		"-1": good_floor,
		"3": "not an object",
		"4": {"killed": []},
		"2": good_floor,
	}

	var record := _assert_kept("floors", _edited(["record", "floors"], floors))

	assert_array((record.previous["floors"] as Dictionary).keys()).is_equal(["2"])
	assert_array((record.previous["floors"]["2"]["killed"] as Dictionary).keys()).is_equal([_VESS])


func test_a_floor_key_past_the_cap_is_kept_as_written() -> void:
	var good_floor: Dictionary = _good_file()["record"]["floors"]["2"]

	var record := _assert_kept("floors", _edited(["record", "floors"], {"99": good_floor}))

	assert_array((record.previous["floors"] as Dictionary).keys()).is_equal(["99"])
	var killed: Dictionary = record.previous["floors"]["99"]["killed"]
	assert_dict(killed[_VESS]).is_equal({"name": "Vess", "killers": ["player"]})


func test_a_malformed_death_entry_is_dropped_and_the_file_kept() -> void:
	var killed := {
		"persona:bad:1": "not an object",
		"persona:bad:2": {"killers": ["player"]},
		"persona:bad:3": {"name": 7, "killers": ["player"]},
		"persona:bad:4": {"name": "Four", "killers": "player"},
		"persona:bad:5": {"name": "Five", "killers": ["dragon", 3]},
		"persona:bad:6": {"name": "  \t\n ", "killers": ["player"]},
		"persona:bad:7": {"name": "Seven"},
		"": {"name": "Ghost", "killers": ["player"]},
		_VESS: {"name": "Vess", "killers": ["player"]},
	}

	var record := _assert_kept("killed", _edited(["record", "floors"], {"2": {"killed": killed}}))

	var kept: Dictionary = record.previous["floors"]["2"]["killed"]
	assert_array(kept.keys()).is_equal([_VESS])


func test_a_long_or_untidy_name_and_id_clamp_on_read() -> void:
	var long_id := "persona:" + "i".repeat(112)
	var killed := {
		long_id: {"name": "N".repeat(60), "killers": ["enemy"]},
		"persona:tidy": {"name": "  Al \t b\n", "killers": ["enemy"]},
	}

	var record := _assert_kept("killed", _edited(["record", "floors"], {"2": {"killed": killed}}))

	var kept: Dictionary = record.previous["floors"]["2"]["killed"]
	assert_int(kept.size()).is_equal(2)
	var clipped_id := long_id.substr(0, LocalRecord.ID_MAX_LEN)
	assert_bool(kept.has(clipped_id)).is_true()
	assert_int(String(kept[clipped_id]["name"]).length()).is_equal(LocalRecord.NAME_MAX_LEN)
	assert_str(kept["persona:tidy"]["name"]).is_equal("Al b")


func test_killers_are_filtered_sorted_and_unique_on_read() -> void:
	var killed := {_VESS: {"name": "Vess", "killers": ["player", "dragon", 3, "enemy", "player"]}}

	var record := _assert_kept("killed", _edited(["record", "floors"], {"2": {"killed": killed}}))

	var entry: Dictionary = record.previous["floors"]["2"]["killed"][_VESS]
	assert_array(entry["killers"]).is_equal(["enemy", "player"])


func test_a_bad_rite_entry_is_dropped_and_the_rest_clamp_on_read() -> void:
	var rites := [3, "", "   ", null, "Zed", "Zed", "R".repeat(60)]

	var record := _assert_kept("rites", _edited(["record", "rites"], rites))

	assert_array(record.previous["rites"]).is_equal(["R".repeat(LocalRecord.NAME_MAX_LEN), "Zed"])


func test_an_over_cap_file_is_trimmed_on_read() -> void:
	var killed := {}
	for index in 40:
		killed["persona:p:%02d" % (39 - index)] = {"name": "Name", "killers": ["enemy"]}
	var rites: Array = []
	for index in 100:
		rites.append("Rite %03d" % (99 - index))
	var data := _good_file()
	data["record"]["floors"] = {"1": {"killed": killed}}
	data["record"]["rites"] = rites

	var record := _assert_kept("over cap", JSON.stringify(data))

	var kept: Dictionary = record.previous["floors"]["1"]["killed"]
	assert_int(kept.size()).is_equal(LocalRecord.MAX_KILLED_PER_FLOOR)
	var ids := kept.keys()
	ids.sort()
	assert_str(ids[0]).is_equal("persona:p:00")
	assert_str(ids[-1]).is_equal("persona:p:31")
	var kept_rites: Array = record.previous["rites"]
	assert_int(kept_rites.size()).is_equal(LocalRecord.MAX_RITES)
	assert_str(kept_rites[0]).is_equal("Rite 000")
	assert_str(kept_rites[-1]).is_equal("Rite 063")


func test_a_death_never_replaces_a_foreign_file() -> void:
	var cases := {
		"prose": "Dear diary, today I descended.",
		"array": "[1, 2, 3]",
		"wrong version": JSON.stringify({"version": 7, "rotation": 2, "record": {}}),
		"bare version": JSON.stringify({"version": 1}),
		"foreign json with version 1": JSON.stringify({"name": "x", "version": 1, "scripts": {}}),
		"oversize": JSON.stringify({"version": 1, "pad": "x".repeat(LocalRecord.MAX_RECORD_CHARS)}),
	}
	for label: String in cases:
		var text: String = cases[label]
		_write_text(_path, text)
		var record := LocalRecord.open(_path)
		assert_bool(record.foreign).override_failure_message(label).is_true()
		record.note_death(2, _VESS, "Vess", LocalRecord.KILLER_PLAYER)

		var wrote := record.close_run(3, LocalRecord.REASON_DEATH)

		assert_bool(wrote).override_failure_message(label).is_false()
		_assert_untouched(label, _path, text)
		var left_tmp := FileAccess.file_exists(_path + _TEMP_SUFFIX)
		assert_bool(left_tmp).override_failure_message(label).is_false()


func test_fresh_then_a_death_leaves_a_foreign_file_whole() -> void:
	var text := "Dear diary, today I descended."
	_write_text(_path, text)
	var record := LocalRecord.open(_path, true)
	assert_bool(record.foreign).is_true()
	record.note_death(2, _VESS, "Vess", LocalRecord.KILLER_PLAYER)

	assert_bool(record.close_run(3, LocalRecord.REASON_DEATH)).is_false()

	_assert_untouched("prose", _path, text)
	assert_bool(FileAccess.file_exists(_path + _TEMP_SUFFIX)).is_false()


func test_save_never_replaces_a_foreign_file() -> void:
	var text := "Dear diary, today I descended."
	_write_text(_path, text)
	var record := LocalRecord.open(_path)
	assert_bool(record.foreign).is_true()

	assert_bool(record.save()).is_false()

	_assert_untouched("prose", _path, text)
	assert_bool(FileAccess.file_exists(_path + _TEMP_SUFFIX)).is_false()


func test_a_valid_record_is_not_foreign_and_a_death_replaces_it() -> void:
	assert_bool(_seed_record(_path, 3).save()).is_true()
	var record := LocalRecord.open(_path)
	assert_bool(record.foreign).is_false()
	assert_int(record.rotation).is_equal(1)
	record.note_death(4, _ORENI, "Oreni", LocalRecord.KILLER_ENEMY)

	assert_bool(record.close_run(5, LocalRecord.REASON_DEATH)).is_true()

	var reread := LocalRecord.open(_path)
	assert_int(reread.rotation).is_equal(2)
	assert_int(reread.previous["deepest"]).is_equal(5)


func test_fresh_removing_a_valid_record_leaves_the_path_writable() -> void:
	assert_bool(_seed_record(_path, 3).save()).is_true()
	var record := LocalRecord.open(_path, true)
	assert_bool(record.foreign).is_false()
	assert_bool(FileAccess.file_exists(_path)).is_false()
	record.note_death(2, _VESS, "Vess", LocalRecord.KILLER_PLAYER)

	assert_bool(record.close_run(3, LocalRecord.REASON_DEATH)).is_true()

	assert_int(LocalRecord.open(_path).rotation).is_equal(1)


func test_a_close_that_writes_nothing_leaves_a_foreign_file_whole() -> void:
	var text := "Dear diary, today I descended."
	_write_text(_path, text)
	var record := LocalRecord.open(_path)
	record.note_death(2, _VESS, "Vess", LocalRecord.KILLER_PLAYER)

	assert_bool(record.close_run(2, LocalRecord.REASON_RETURNED)).is_false()
	assert_bool(record.close_run(2, "abandoned")).is_false()

	_assert_untouched("prose", _path, text)
	assert_bool(FileAccess.file_exists(_path + _TEMP_SUFFIX)).is_false()


func test_a_foreign_temp_file_is_never_replaced() -> void:
	var temporary := _path + _TEMP_SUFFIX
	var prose := "Dear diary, today I descended."
	_write_text(temporary, prose)
	var record := LocalRecord.open(_path)
	assert_bool(record.foreign).is_false()
	record.note_death(2, _VESS, "Vess", LocalRecord.KILLER_PLAYER)

	assert_bool(record.close_run(3, LocalRecord.REASON_DEATH)).is_false()

	_assert_untouched("temp, path absent", temporary, prose)
	assert_bool(FileAccess.file_exists(_path)).is_false()

	var original := JSON.stringify(_good_file())
	_write_text(_path, original)
	var again := LocalRecord.open(_path)
	assert_bool(again.foreign).is_false()
	assert_int(again.rotation).is_equal(4)
	again.note_death(2, _VESS, "Vess", LocalRecord.KILLER_PLAYER)

	assert_bool(again.close_run(3, LocalRecord.REASON_DEATH)).is_false()

	_assert_untouched("record beside a foreign temp", _path, original)
	_assert_untouched("temp, record present", temporary, prose)


func test_a_leftover_temp_that_is_a_record_is_replaced() -> void:
	var temporary := _path + _TEMP_SUFFIX
	_write_text(temporary, JSON.stringify(_good_file()))
	var record := LocalRecord.open(_path)
	record.note_death(2, _VESS, "Vess", LocalRecord.KILLER_PLAYER)

	assert_bool(record.close_run(3, LocalRecord.REASON_DEATH)).is_true()

	assert_int(LocalRecord.open(_path).rotation).is_equal(1)
	assert_bool(FileAccess.file_exists(temporary)).is_false()


func _seed_record(path: String, deepest: int) -> LocalRecord:
	return (
		LocalRecord
		. from_dict(
			{
				"rotation": 1,
				"record":
				{
					"deepest": deepest,
					"floors": {"2": {"killed": {_VESS: {"name": "Vess", "killers": ["player"]}}}},
					"rites": [],
				},
			},
			path
		)
	)


func _write_text(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	assert_object(file).is_not_null()
	file.store_string(text)
	file.close()


func _pair_less(a: Array, b: Array) -> bool:
	if a[0] != b[0]:
		return a[0] < b[0]
	return a[1] < b[1]


## A record file as `_write` would write it, rotation 4: the file every
## per-field case below edits one field of.
func _good_file() -> Dictionary:
	return {
		"version": 1,
		"rotation": 4,
		"record":
		{
			"deepest": 3,
			"floors": {"2": {"killed": {_VESS: {"name": "Vess", "killers": ["player"]}}}},
			"rites": ["Answering Step"],
		},
	}


## `_good_file()`'s JSON with the value at `keys` (a path of dictionary keys)
## set to `value`, or erased.
func _edited(keys: Array, value: Variant = null, erase := false) -> String:
	var data := _good_file()
	var holder: Dictionary = data
	for key: String in keys.slice(0, -1):
		holder = holder[key]
	var last: String = keys[-1]
	if erase:
		holder.erase(last)
	else:
		holder[last] = value
	return JSON.stringify(data)


## `text` at `_path` is not a record: it reads as rotation zero with nothing
## remembered, is foreign, and is left as it was.
func _assert_rejected(label: String, text: String) -> void:
	_write_text(_path, text)
	var record := LocalRecord.open(_path)
	assert_int(record.rotation).override_failure_message(label).is_equal(0)
	assert_int(record.previous["deepest"]).override_failure_message(label).is_equal(0)
	assert_dict(record.previous["floors"]).override_failure_message(label).is_empty()
	assert_array(record.previous["rites"]).override_failure_message(label).is_empty()
	assert_bool(record.foreign).override_failure_message(label).is_true()
	_assert_untouched(label, _path, text)


## `text` at `_path` is a record: its rotation (4, `_good_file()`'s) is adopted
## and it is not foreign. The record, for the case's own assertions.
func _assert_kept(label: String, text: String) -> LocalRecord:
	_write_text(_path, text)
	var record := LocalRecord.open(_path)
	assert_int(record.rotation).override_failure_message(label).is_equal(4)
	assert_bool(record.foreign).override_failure_message(label).is_false()
	return record


## The file at `file_path` exists and holds exactly `text`. Every case text is
## ASCII, so a string compare is a byte compare.
func _assert_untouched(label: String, file_path: String, text: String) -> void:
	assert_bool(FileAccess.file_exists(file_path)).override_failure_message(label).is_true()
	assert_str(FileAccess.get_file_as_string(file_path)).override_failure_message(label).is_equal(
		text
	)
