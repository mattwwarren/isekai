extends GdUnitTestSuite

# RFC 0018 H3 (#1087): the skill row on the local body's pool panel. Its cells, the lit and dim
# states, the reason line, the fit at phone size, and the source it reads. The clock is injected
# through `tick(now_ms)` and the row's own `_process` is off, so the test is the only clock
# (D-WALL, D-TURN). No test here hits a model (D-LLM).

const SKILL_A := "skill:row-a"
const SKILL_B := "skill:row-b"

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	SkillLedger.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena._floor_loaded = true
	TestSupport.set_tick(_arena, 0)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	_row().set_process(false)


func after_test() -> void:
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _panel() -> PoolPanel:
	return _player.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel


func _row() -> SkillRow:
	return _panel().skill_row()


func _grant(skill_id: String, cost: float, skill_name: String) -> void:
	var skill := TestSupport.make_skill(
		{"id": skill_id, "name": skill_name, "costs": {"mana": cost}}
	)
	assert_bool(SkillLedger.apply_grant(_player.actor_id, skill)).is_true()


## A point on the middle of cell `index`, in row coordinates.
func _cell_point(index: int) -> Vector2:
	return Vector2(
		UITokens.SKILL_ROW_WIDTH * 0.5,
		UITokens.SKILL_ROW_HEADER_HEIGHT + UITokens.SKILL_ROW_LINE_HEIGHT * (index + 0.5)
	)


# --- Presence and source ------------------------------------------------------


func test_the_row_exists_on_the_local_panel_only() -> void:
	assert_object(_row()).is_not_null()
	var npc: NPCSquare = auto_free(TestSupport.make_npc())
	_arena.actors.add_child(npc, true)
	assert_object(npc.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_LAYER)).is_null()


func test_it_lists_each_fireable_skill_in_ledger_order_with_a_hand_absent() -> void:
	_grant(SKILL_A, 0.0, "Tide Step")
	_grant(SKILL_B, 0.0, "Riptide")
	_panel().refresh()
	assert_array(_row().cell_ids()).is_equal([SKILL_A, SKILL_B])


func test_with_a_hand_only_the_armed_skills_show_in_armed_order() -> void:
	_grant(SKILL_A, 0.0, "Tide Step")
	_grant(SKILL_B, 0.0, "Riptide")
	_arena.run_state.armed_hands[_player.actor_id] = [SKILL_B]
	_panel().refresh()
	assert_array(_row().cell_ids()).is_equal([SKILL_B])


# --- Lit ----------------------------------------------------------------------


func test_a_fired_skill_lights_for_lit_ms_and_no_longer() -> void:
	_grant(SKILL_A, 0.0, "Tide Step")
	_panel().refresh()
	var row := _row()
	row.tick(1000)
	EffectInterpreter.stamp_applied(_player, [SKILL_A])
	row.tick(2000)
	assert_bool(row.is_lit(SKILL_A)).is_true()
	row.tick(2000 + SkillRow.LIT_MS - 1)
	assert_bool(row.is_lit(SKILL_A)).is_true()
	row.tick(2000 + SkillRow.LIT_MS)
	assert_bool(row.is_lit(SKILL_A)).is_false()


func test_a_press_that_fires_two_skills_lights_both_and_not_a_third() -> void:
	_grant(SKILL_A, 0.0, "Tide Step")
	_grant(SKILL_B, 0.0, "Riptide")
	_grant("skill:row-c", 0.0, "Stone Ward")
	_panel().refresh()
	var row := _row()
	row.tick(1000)
	EffectInterpreter.stamp_applied(_player, [SKILL_A, SKILL_B])
	row.tick(2000)
	assert_bool(row.is_lit(SKILL_A)).is_true()
	assert_bool(row.is_lit(SKILL_B)).is_true()
	assert_bool(row.is_lit("skill:row-c")).is_false()


func test_the_same_skill_fired_twice_lights_once_and_extends_the_deadline() -> void:
	_grant(SKILL_A, 0.0, "Tide Step")
	_panel().refresh()
	var row := _row()
	row.tick(1000)
	EffectInterpreter.stamp_applied(_player, [SKILL_A])
	row.tick(2000)
	EffectInterpreter.stamp_applied(_player, [SKILL_A])
	row.tick(2000 + SkillRow.LIT_MS - 10)
	assert_bool(row.is_lit(SKILL_A)).is_true()
	row.tick(2000 + SkillRow.LIT_MS + 1)
	assert_bool(row.is_lit(SKILL_A)).is_true()


func test_a_body_that_already_fired_lights_nothing_at_attach() -> void:
	_grant(SKILL_A, 0.0, "Tide Step")
	EffectInterpreter.stamp_applied(_player, [SKILL_A])
	_panel().refresh()
	_row().tick(1000)
	assert_bool(_row().is_lit(SKILL_A)).is_false()


func test_lit_ms_is_the_floating_fire_line_fade() -> void:
	assert_int(SkillRow.LIT_MS).is_equal(FeedbackParams.new().skill_fire_text_fade_ms)


# --- Dim ----------------------------------------------------------------------


func test_a_costed_skill_the_mana_cannot_carry_is_dim_until_mana_returns() -> void:
	_grant(SKILL_A, 12.0, "Tide Step")
	TestSupport.set_pools(_player, 100.0, 7.0)
	_panel().refresh()
	assert_bool(_row().is_dim(SKILL_A)).is_true()
	TestSupport.set_pools(_player, 100.0, 20.0)
	_panel().refresh()
	assert_bool(_row().is_dim(SKILL_A)).is_false()


func test_a_free_skill_is_never_dim_and_negative_mana_dims_a_costed_one() -> void:
	_grant(SKILL_A, 0.0, "Tide Step")
	_grant(SKILL_B, 4.0, "Riptide")
	TestSupport.set_pools(_player, 100.0, -5.0)
	_panel().refresh()
	assert_bool(_row().is_dim(SKILL_A)).is_false()
	assert_bool(_row().is_dim(SKILL_B)).is_true()


func test_two_costed_skills_each_fit_alone_so_neither_is_dim() -> void:
	# The row's dim test is per skill, not the interpreter's running tally.
	_grant(SKILL_A, 12.0, "Tide Step")
	_grant(SKILL_B, 12.0, "Riptide")
	TestSupport.set_pools(_player, 100.0, 20.0)
	_panel().refresh()
	assert_bool(_row().is_dim(SKILL_A)).is_false()
	assert_bool(_row().is_dim(SKILL_B)).is_false()


# --- Reason -------------------------------------------------------------------


func test_tapping_a_dim_line_shows_its_reason_and_not_build() -> void:
	_grant(SKILL_A, 12.0, "Tide Step")
	TestSupport.set_pools(_player, 100.0, 7.0)
	_panel().refresh()
	var row := _row()
	row.tick(1000)
	assert_bool(row.activate_local(_cell_point(0), 1000)).is_true()
	assert_bool(row.reason_visible()).is_true()
	assert_str(row.reason_text()).is_equal("Tide Step needs 12 mana and you have 7.")
	assert_bool(_player.screens.build_screen().visible).is_false()
	row.tick(1000 + SkillRow.REASON_MS - 1)
	assert_bool(row.reason_visible()).is_true()
	row.tick(1000 + SkillRow.REASON_MS)
	assert_bool(row.reason_visible()).is_false()


func test_a_line_that_can_fire_shows_no_reason() -> void:
	_grant(SKILL_A, 12.0, "Tide Step")
	TestSupport.set_pools(_player, 100.0, 20.0)
	_panel().refresh()
	_row().activate_local(_cell_point(0), 1000)
	assert_bool(_row().reason_visible()).is_false()


# --- Fit and cap --------------------------------------------------------------


func test_three_skills_fit_inside_each_reference_and_phone_viewport() -> void:
	for skill_id: String in ["skill:row-1", "skill:row-2", "skill:row-3"]:
		_grant(skill_id, 0.0, skill_id)
	_panel().refresh()
	assert_int(_row().cell_count()).is_equal(3)
	for viewport: Vector2 in [Vector2(1152, 648), Vector2(2640, 1080), Vector2(844, 390)]:
		_panel()._fit_to(viewport)
		(
			assert_bool(Rect2(Vector2.ZERO, viewport).encloses(_panel().panel_rect()))
			. override_failure_message("panel leaves viewport at %s" % viewport)
			. is_true()
		)


func test_more_skills_than_the_cap_show_the_cap_and_a_count() -> void:
	for index: int in range(UITokens.SKILL_ROW_MAX_SHOWN + 2):
		_grant("skill:row-%d" % index, 0.0, "Skill %d" % index)
	_panel().refresh()
	assert_int(_row().cell_count()).is_equal(UITokens.SKILL_ROW_MAX_SHOWN)
	assert_str(_row().header_text()).is_equal("Skills +2")


func test_the_row_has_no_scroll_container_and_its_lines_fit_its_width() -> void:
	_grant(SKILL_A, 12.0, "A name far too long for the line at all")
	_panel().refresh()
	assert_array(_row().find_children("*", "ScrollContainer", true, false)).is_empty()
	assert_float(_row().custom_minimum_size.x).is_less_equal(
		UITokens.PANEL_POOLS.x - UITokens.SPACE_2 * 2.0
	)


## The phone top row's form (#1192): one line of chips at the row's height, back to the full
## design height in the column form.
func test_the_compact_form_is_one_line_and_the_column_form_comes_back() -> void:
	var row := SkillRow.new()
	add_child(row)
	auto_free(row)
	await get_tree().process_frame
	row.set_compact(true)
	assert_float(row.custom_minimum_size.y).is_equal(UITokens.SKILL_ROW_LINE_HEIGHT)
	row.set_compact(false)
	assert_float(row.custom_minimum_size.y).is_equal(SkillRow.design_height())
	assert_float(row.custom_minimum_size.x).is_equal(UITokens.SKILL_ROW_WIDTH)
