extends GdUnitTestSuite

var _editor: PracticeEditor
var _state: Dictionary
var _changes: Array
var _commits: Array
var _profiles: Array
var _retries: int


func before_test() -> void:
	_changes = []
	_commits = []
	_profiles = []
	_retries = 0
	_state = Practice.snapshot()
	_editor = PracticeEditor.new()
	_editor.size = Vector2(308, 340)
	add_child(_editor)
	_editor.changed.connect(_preview)
	_editor.committed.connect(_record_commit)
	_editor.retried.connect(func(): _retries += 1)
	_editor.profile_changed.connect(_switch)


func after_test() -> void:
	_editor.free()
	# Retired rows are queued until the button signal has unwound.
	await get_tree().process_frame
	TestSupport.assert_input_flag_clear(self)


func test_overflow_requires_edit_then_enter_commits_despite_button_focus() -> void:
	_editor.select_target("A", false)
	_editor.select_target("B", false)
	_editor.select_target("C", false)
	_editor.select_target("D", false)
	assert_array(_changes.back()).is_equal(["A", "B", "C"])
	assert_bool(_button("Commit").disabled).is_true()
	_key(KEY_ENTER)
	assert_array(_commits).is_empty()
	_key(KEY_BACKSPACE)
	_button("Earlier").pressed.emit()
	_button("Retry").grab_focus()
	_key(KEY_ENTER)
	assert_int(_retries).is_zero()
	assert_array(_commits).is_equal([["B", "A"]])


func test_quick_requires_empty_and_playback_locks_until_next_window() -> void:
	_editor.select_target("A", false)
	_editor.select_target("B", true)
	assert_array(_changes).is_equal([["A"]])
	assert_array(_commits).is_empty()
	_button("Clear").pressed.emit()
	_editor.select_target("B", true)
	assert_array(_commits).is_equal([["B"]])
	_key(KEY_R)
	_key(KEY_ENTER)
	_key(KEY_BACKSPACE)
	_editor.select_target("D", false)
	assert_bool(_button("FloorFive").disabled).is_true()
	assert_int(_retries).is_zero()
	assert_array(_changes).is_equal([["A"], [], ["B"]])
	_editor.finish(false)
	_key(KEY_ENTER)
	assert_array(_commits).is_equal([["B"]])
	assert_bool(_button("Remove").disabled).is_true()
	_editor.select_target("D", false)
	assert_array(_changes.back()).is_equal(["D"])
	_button("Commit").pressed.emit()
	_editor.finish(true)
	_editor.select_target("C", true)
	assert_array(_commits).is_equal([["B"], ["D"]])
	_key(KEY_R)
	assert_int(_retries).is_equal(1)


func test_profile_reset_is_silent_and_repeats_are_editable() -> void:
	_editor.select_target("A", false)
	_button("FloorFive").pressed.emit()
	assert_array(_changes).is_equal([["A"]])
	assert_array(_profiles).is_equal([true])
	assert_bool(_button("Commit").disabled).is_true()
	for target in ["D", "D", "B", "A", "C"]:
		_editor.select_target(target, false)
	assert_array(_changes.back()).is_equal(["D", "D", "B", "A", "C"])
	assert_bool(_button("Commit").disabled).is_true()
	_button("Remove").pressed.emit()
	assert_array(_changes.back()).is_equal(["D", "B", "A", "C"])
	assert_bool(_button("Commit").disabled).is_false()
	_button("Undo").pressed.emit()
	assert_array(_changes.back()).is_equal(["D", "B", "A"])
	_button("Starter").pressed.emit()
	assert_array(_profiles).is_equal([true, false])


func _preview(targets: Array) -> void:
	_changes.append(targets)
	_editor.show_preview(PracticeResolver.new().preview(_state, Practice.chart(_state, targets)))


func _record_commit(targets: Array) -> void:
	_commits.append(targets)
	_editor.set_locked(true)


func _switch(specialist: bool) -> void:
	_profiles.append(specialist)
	_state = Practice.snapshot(specialist)
	_editor.reset(specialist)


func _button(caption: String) -> Button:
	return _editor.find_child(caption, true, false) as Button


func _key(code: Key) -> void:
	for down in [true, false]:
		var event := InputEventKey.new()
		event.keycode = code
		event.physical_keycode = code
		event.pressed = down
		get_viewport().push_input(event)
