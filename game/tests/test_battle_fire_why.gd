extends GdUnitTestSuite

## #1172 (R1, R2): the reason a held skill did not fire rides inline in the bar's one
## `FirePreview` label and its tooltip, and in the touch status suffix. No row, panel growth or
## packer change: the bar's height, `bar_top` and every button stay where they are, and a long
## reason clips the preview before it squeezes the status (#1174). Scaffolding follows
## `test_hold_inputs.gd` and `test_battle_infusion_buttons.gd`.

const A := "skill:ba"
const B := "skill:bb"
const C := "skill:bc"
const LONG_NAME := "Warden of the Drowned Bell-Tower Stair and the Keeper of Lamps"
const SIZES := [Vector2(1152.0, 648.0), Vector2(1024.0, 768.0)]

var _arena: Arena
var _player: PlayerActor
var _menu: BattleActionMenu


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	var fight := TestSupport.make_combat_arena(_arena)
	_player = auto_free(fight["player"])
	_arena.run_state.run_seed = 1
	_arena.turn_controller.enabled = true
	_menu = TestSupport.make_battle_menu(_arena, _player)
	add_child(_menu)
	_arena.turn_controller.begin_battle(_player)


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _grant(skill_id: String, trigger := "dodge_burst") -> void:
	(
		assert_bool(
			EffectSupport.grant_costed(
				_player, skill_id, [EffectSupport.range_effect(1.0)], 0.0, trigger
			)
		)
		. is_true()
	)


func _show() -> void:
	_menu._process(0.0)


func _preview() -> Label:
	return _menu._hold_row.preview()


func _text() -> String:
	return _preview().text


func _button_positions() -> Dictionary:
	var out: Dictionary = {}
	for key: String in _menu._buttons.keys():
		out[key] = (_menu._buttons[key] as Button).global_position
	out["hold"] = (_menu._hold_flow.get_node("Hold") as Button).global_position
	return out


func test_a_non_firing_skill_names_its_reason_in_the_one_preview_label() -> void:
	_grant(A)
	var nodes_before := _menu._panel.get_child_count()

	_show()

	assert_str(_text()).starts_with("fires: none  •  Tide Step: trigger not met yet")
	assert_str(_text()).not_contains("more")
	assert_bool(_preview().clip_text).is_true()
	assert_int(_menu._panel.get_child_count()).is_equal(nodes_before)


func test_a_second_non_firing_skill_adds_a_count_and_a_firing_skill_adds_no_row() -> void:
	_grant(A)
	_grant(B)
	_show()
	assert_str(_text()).ends_with("trigger not met yet +1 more")

	SkillLedger.clear()
	_grant(A)
	for _index in 4:
		TestSupport.resolve_dodge(_player)
	TestSupport.set_pools(_player, 100.0, 100.0)
	_show()
	assert_str(_text()).starts_with("fires: Tide Step")
	assert_str(_text()).not_contains("  •  ")


func test_the_tooltip_lists_every_non_firing_skill_with_the_verb_the_probe_names() -> void:
	_grant(A)
	_grant(B, "dodge_then_strike")
	TestSupport.resolve_dodge(_player)
	TestSupport.resolve_dodge(_player)
	_show()

	var lines := _preview().tooltip_text.split("\n")

	assert_int(lines.size()).is_equal(2)
	assert_str(lines[0]).is_equal("Tide Step: trigger not met yet, needs dodge")
	assert_str(lines[1]).is_equal("Tide Step: trigger not met yet, needs strike")
	assert_int(_preview().mouse_filter).is_not_equal(Control.MOUSE_FILTER_IGNORE)


func test_hold_hides_the_reason_and_the_tooltip() -> void:
	_grant(A)
	_show()
	assert_str(_preview().tooltip_text).is_not_empty()

	_menu._selector.toggle_hold()
	_show()

	assert_str(_text()).is_equal(FirePreview.line(FirePreview.read(_player), true))
	assert_str(_preview().tooltip_text).is_empty()


func test_a_body_with_no_skills_shows_the_plain_line_and_no_tooltip() -> void:
	_show()

	assert_str(_text()).is_equal("fires: none")
	assert_str(_preview().tooltip_text).is_empty()


## The cache: rows are rebuilt when an event, the mana pool or the hand changes, and only then.
func test_the_rows_are_cached_until_the_state_key_moves() -> void:
	_grant(A)
	_show()
	var sentinel := [{"id": "x", "name": "x", "reason": "not_yet", "verb": "", "text": "SENTINEL"}]

	_menu._hold_row._why_rows = sentinel
	_show()
	assert_str(_text()).contains("SENTINEL")

	TestSupport.set_pools(_player, 100.0, 50.0)
	_show()
	assert_str(_text()).not_contains("SENTINEL")

	_menu._hold_row._why_rows = sentinel
	_show()
	assert_str(_text()).contains("SENTINEL")
	TestSupport.resolve_dodge(_player)
	_show()
	assert_str(_text()).not_contains("SENTINEL")

	_menu._hold_row._why_rows = sentinel
	assert_bool(EffectSupport.seed_hand(_arena, _player, 6)).is_true()
	_show()
	assert_str(_text()).not_contains("SENTINEL")


## Nothing shifts: with a reason showing, the bar's height, its top and every button's place
## equal those of the same bar with no held skill.
func test_a_reason_moves_no_button_and_does_not_grow_the_bar() -> void:
	for size: Vector2 in SIZES:
		SkillLedger.clear()
		_menu._fit_to(size)
		_show()
		await get_tree().process_frame
		var bar_height := _menu._bar_size.y
		var bar_top := _menu.bar_top()
		var positions := _button_positions()
		assert_str(_text()).is_equal("fires: none")

		_grant(A)
		_grant(B)
		_grant(C)
		_show()
		await get_tree().process_frame

		assert_str(_text()).contains("trigger not met yet")
		assert_float(_menu._bar_size.y).is_equal_approx(bar_height, 0.01)
		assert_float(_menu.bar_top()).is_equal_approx(bar_top, 0.01)
		var after := _button_positions()
		assert_array(after.keys()).contains_exactly_in_any_order(positions.keys())
		for key: String in positions.keys():
			assert_vector(after[key]).is_equal_approx(positions[key], Vector2.ONE * 0.01)


## The preview is capped so a long reason clips itself: the status label keeps at least its
## floor, the same measure the #1174 cases use.
func test_a_long_reason_clips_the_preview_and_the_status_keeps_its_floor() -> void:
	_menu._fit_to(Vector2(1024.0, 768.0))
	for skill_id: String in [A, B, C]:
		_grant(skill_id)
	for entry: Dictionary in SkillLedger.skills_for(_player.actor_id):
		entry["name"] = LONG_NAME
	TestSupport.resolve_dodge(_player)
	TestSupport.resolve_dodge(_player)
	_show()
	await get_tree().process_frame
	_show()
	var label: Label = _menu._status
	var font := label.get_theme_font("font")
	var font_size := label.get_theme_font_size("font_size")
	if font.get_string_size("W", HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x <= 0.0:
		push_warning("text server cannot measure; the fit case stood down, nothing was measured")
		return
	var floor_text := TurnStatus.battle_line(10, TurnStatus.INTENT_INCOMING % 1, "Enemy", "", false)
	var status_floor := font.get_string_size(floor_text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x

	assert_str(_text()).contains(LONG_NAME)
	assert_float(label.size.x).is_greater_equal(status_floor - 0.5)
	assert_float(_preview().get_combined_minimum_size().x).is_less(
		font.get_string_size(_text(), HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	)


func test_the_touch_suffix_carries_the_first_reason_and_a_count_without_a_verb() -> void:
	var selector := InfusionSelector.new()
	_grant(A)
	assert_str(TouchHold.status_suffix(_player, selector, true)).is_equal(
		"  •  fires: none  •  Tide Step: trigger not met yet"
	)

	_grant(B)
	TestSupport.resolve_dodge(_player)
	TestSupport.resolve_dodge(_player)
	var suffix := TouchHold.status_suffix(_player, selector, true)
	assert_str(suffix).ends_with("trigger not met yet +1 more")
	assert_str(suffix).not_contains("needs")


func test_the_touch_suffix_is_empty_when_it_cannot_show_and_plain_while_holding() -> void:
	var selector := InfusionSelector.new()
	_grant(A)
	assert_str(TouchHold.status_suffix(_player, selector, false)).is_empty()
	assert_str(TouchHold.status_suffix(null, selector, true)).is_empty()
	assert_str(TouchHold.status_suffix(_player, null, true)).is_empty()

	selector.toggle_hold()

	assert_str(TouchHold.status_suffix(_player, selector, true)).is_equal(
		"  •  " + FirePreview.line(FirePreview.read(_player), true)
	)
