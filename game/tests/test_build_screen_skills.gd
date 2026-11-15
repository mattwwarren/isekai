extends GdUnitTestSuite

# The Build screen's skill rows (#782 R3): every skill the body holds is one row
# with its name, its displayed proficiency and its effects line, and the rows
# scroll, so a body holding thirty-four skills can read every one. The header,
# the build summary and the slot lines stay in the screen's label, which the
# slot suites read (`test_build_screen_slots.gd`).

const ACTOR := "player:built"
const OTHER := "player:other"
const SEED := 20261006
const MANY := 34

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	SkillLedger.clear()
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(SEED)
	_player = auto_free(TestSupport.make_player(ACTOR))
	_arena.actors.add_child(_player, true)


## Two idle frames, for `test_build_screen_slots.gd`'s reason.
func after_test() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_thirty_four_skills_each_show_name_proficiency_and_effects() -> void:
	var granted := LedgerSupport.grant_many(self, ACTOR, MANY)
	var screen := await _open()

	var rows := screen.skill_rows()

	assert_int(rows.size()).is_equal(MANY)
	for index: int in rows.size():
		var skill: Dictionary = granted[index]
		var row := rows[index]
		assert_str(_text(row, "Head/Name")).is_equal("Skill %02d" % index)
		assert_str(_text(row, "Head/Proficiency")).is_equal(SkillReadout.percent_text(skill))
		assert_str(_text(row, "Effects")).is_equal(EffectsSummary.summarize_skill(skill))
		assert_str(_text(row, "Effects")).is_not_empty()
	# Literal pins, so the row is not only checked against the function it calls.
	assert_str(_text(rows[0], "Head/Proficiency")).is_equal("0%")
	assert_str(_text(rows[1], "Head/Proficiency")).is_equal("25%")
	assert_str(_text(rows[3], "Head/Proficiency")).is_equal("75%")
	assert_str(_text(rows[4], "Head/Proficiency")).is_equal("91%")
	assert_str(_text(rows[0], "Effects")).is_equal("Increases dodge reach by 1")
	assert_str(_text(rows[MANY - 1], "Effects")).is_equal("Increases dodge reach by %d" % MANY)


func test_every_row_is_reachable_by_scrolling() -> void:
	LedgerSupport.grant_many(self, ACTOR, MANY)
	var screen := await _open()
	var scroll := screen.skill_scroll()

	var bar := scroll.get_v_scroll_bar()
	(
		assert_float(bar.max_value)
		. override_failure_message("thirty-four rows must overflow the panel")
		. is_greater(bar.page)
	)
	assert_int(scroll.horizontal_scroll_mode).is_equal(ScrollContainer.SCROLL_MODE_DISABLED)
	# The wrapping label and the rows take the scroll area's width, less its bar,
	# rather than collapsing to a word a line.
	var usable := scroll.size.x - bar.size.x
	assert_float(screen._content.size.x).is_equal_approx(usable, 1.0)
	assert_float(screen.skill_rows()[0].size.x).is_equal_approx(usable, 1.0)
	for row: Control in screen.skill_rows():
		scroll.ensure_control_visible(row)
		await get_tree().process_frame
		var view := scroll.get_global_rect()
		var rect := row.get_global_rect()
		(
			assert_float(rect.position.y)
			. override_failure_message("%s starts above the scroll area" % row.name)
			. is_greater_equal(view.position.y - 1.0)
		)
		(
			assert_float(rect.end.y)
			. override_failure_message("%s ends below the scroll area" % row.name)
			. is_less_equal(view.end.y + 1.0)
		)


func test_refresh_replaces_rows_instead_of_appending() -> void:
	LedgerSupport.grant_many(self, ACTOR, MANY)
	var screen := await _open()

	screen.refresh()
	screen.refresh()

	assert_int(screen.skill_rows().size()).is_equal(MANY)
	LedgerSupport.grant_skill(self, ACTOR, "skill:extra", 10.0)
	screen.refresh()
	assert_int(screen.skill_rows().size()).is_equal(MANY + 1)


func test_header_and_slots_stay_in_the_label_and_skills_leave_it() -> void:
	LedgerSupport.grant_many(self, ACTOR, 3)
	RunSlots.store(
		_arena.run_state.body_slots, ACTOR, {"held": 2, "unlocked": true, "next_price": 30.0}
	)
	var screen := await _open()

	var text := screen._content.text
	var lines := text.split("\n")

	assert_str(text).not_contains("LLM:")
	assert_str(text).not_contains("Skill 00")
	assert_str(lines[0]).is_equal("BUILD")
	assert_str(lines[2]).contains("Level %d" % _arena.run_state.level)
	for line: String in RunSlots.build_lines(_arena.run_state.body_slots, ACTOR):
		assert_str(text).contains(line)
	for line: String in _arena.run_state.build_summary(_player):
		assert_bool(line.begins_with("LLM:")).is_false()


func test_another_bodys_skills_never_show_and_an_empty_ledger_shows_no_rows() -> void:
	var screen := await _open()
	assert_int(screen.skill_rows().size()).is_equal(0)

	LedgerSupport.grant_skill(self, OTHER, "skill:elsewhere", 50.0)
	screen.refresh()

	assert_int(screen.skill_rows().size()).is_equal(0)


func _open() -> BuildScreen:
	var screen := _player.screens.build_screen()
	screen.open()
	await get_tree().process_frame
	await get_tree().process_frame
	return screen


func _text(row: Control, path: String) -> String:
	var label := row.get_node_or_null(path) as Label
	return "<missing %s>" % path if label == null else label.text
