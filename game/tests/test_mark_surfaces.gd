extends GdUnitTestSuite

# RFC 0018 B1 (proposal D-MARKS): where the verb mark is drawn. Every verb row on the battle
# bar carries its verb's mark beside its word, infused rows included (operator resolution R1:
# an infused strike is the strike mark, with no damage-type modifier and no hue), and the touch
# verb circles carry it above the word. The answer action, Talk and Back are not verbs and stay
# unmarked. A mark is never shown alone: every one sits in a button that still has its word.
#
# The menu setup follows `test_hold_inputs.gd`; the infused grants follow
# `test_battle_infusion_buttons.gd`.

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
	auto_free(fight["enemy"])
	_arena.run_state.run_seed = 1
	_arena.turn_controller.enabled = true
	_menu = TestSupport.make_battle_menu(_arena, _player)
	auto_free(_menu)
	add_child(_menu)
	_arena.turn_controller.begin_battle(_player)


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _marks_of(node: Node) -> Array[VerbMark]:
	var found: Array[VerbMark] = []
	for child: Node in node.get_children():
		if child is VerbMark:
			found.append(child)
	return found


func _all_marks(node: Node, found: Array[VerbMark]) -> Array[VerbMark]:
	if node is VerbMark:
		found.append(node)
	for child: Node in node.get_children():
		_all_marks(child, found)
	return found


func _show() -> void:
	_menu._process(0.0)


func _infused_keys() -> Array:
	var keys: Array = []
	for key: String in _menu._buttons.keys():
		if "+" in key:
			keys.append(key)
	return keys


func _infused_container() -> Node:
	return _menu._panel.find_child("InfusedActions", true, false)


func _grant(damage_type: String) -> void:
	TestSupport.grant_to(
		_player,
		[TestSupport.make_shape_effect({"damage_type": damage_type})],
		"skill:%s" % damage_type
	)


func _button_with_text(row: Node, text: String) -> Button:
	for child: Node in row.get_children():
		if child is Button and (child as Button).text == text:
			return child
	return null


## The minimum width a plain button of `text` asks for under the project theme.
func _plain_min_x(text: String) -> float:
	var plain: Button = auto_free(Button.new())
	plain.text = text
	add_child(plain)
	return plain.get_combined_minimum_size().x


func test_each_battle_bar_verb_button_shows_its_mark_and_its_word() -> void:
	var verbs: Array = BattleActionMenu.MAIN_ACTIONS + BattleActionMenu.SOCIAL_ACTIONS
	for verb: String in verbs:
		var button := _menu._buttons[verb] as Button
		var marks := _marks_of(button)
		assert_int(marks.size()).override_failure_message(verb).is_equal(1)
		assert_str(marks[0].mark_key).is_equal(verb)
		assert_int(marks[0].mark_px).is_equal(VerbMarkButton.MARK_PX)
		assert_int(marks[0].mark_px).is_equal(16)
		assert_str(button.text).is_not_empty()
		assert_str(button.text).contains(verb.capitalize())


func test_non_verb_buttons_get_no_mark() -> void:
	var answer := _menu._buttons[BattleActionMenu.ANSWER_ACTION] as Button
	assert_array(_marks_of(answer)).is_empty()
	var talk := _button_with_text(_menu._main_row, "Talk [T]")
	var back := _button_with_text(_menu._social_row, "Back")
	assert_object(talk).is_not_null()
	assert_object(back).is_not_null()
	assert_array(_marks_of(talk)).is_empty()
	assert_array(_marks_of(back)).is_empty()


func test_a_mark_is_never_shown_alone() -> void:
	var marks := _all_marks(_menu, [])
	assert_int(marks.size()).is_greater(0)
	for mark: VerbMark in marks:
		var parent := mark.get_parent() as BaseButton
		assert_object(parent).is_not_null()
		assert_str((parent as Button).text).is_not_empty()
	var strike: String = ContractLoader.verbs()[0]
	var empty: Button = auto_free(Button.new())
	add_child(empty)
	assert_object(VerbMarkButton.attach(empty, strike)).is_null()
	assert_array(_marks_of(empty)).is_empty()
	var worded: Button = auto_free(Button.new())
	worded.text = "word"
	add_child(worded)
	assert_object(VerbMarkButton.attach(worded, "levitate")).is_null()
	assert_array(_marks_of(worded)).is_empty()
	var loose: Button = auto_free(Button.new())
	loose.text = "word"
	assert_object(VerbMarkButton.attach(loose, strike)).is_null()
	assert_array(_marks_of(loose)).is_empty()
	# A second attach does not stack a second mark on the same button.
	assert_object(VerbMarkButton.attach(worded, strike)).is_not_null()
	assert_object(VerbMarkButton.attach(worded, strike)).is_null()
	assert_int(_marks_of(worded).size()).is_equal(1)


func test_the_label_rewrite_keeps_the_mark_and_the_word() -> void:
	_menu.refresh()
	var button := _menu._buttons["persuade"] as Button
	assert_str(button.text).starts_with("Persuade (")
	assert_int(_marks_of(button).size()).is_equal(1)
	assert_str(button.text).is_not_empty()


func test_the_main_row_and_the_talk_open_social_row_still_fit_their_line() -> void:
	_menu._fit_to(StatusSupport.DESKTOP)
	var line := _menu._panel.size.x - 2.0 * UITokens.SPACE_3
	for verb: String in BattleActionMenu.MAIN_ACTIONS:
		var button := _menu._buttons[verb] as Button
		var expected := maxf(
			BattleActionMenu.BUTTON_WIDTH_PX,
			_plain_min_x(button.text) + VerbMarkButton.RESERVE_PX + VerbCostChip.RESERVE_PX
		)
		assert_float(button.get_combined_minimum_size().x).is_equal_approx(expected, 0.01)
	(_menu._buttons[BattleActionMenu.ANSWER_ACTION] as Button).visible = true
	assert_float(StatusSupport.row_natural_width(_menu._main_row)).is_less_equal(line)
	_menu._toggle_social()
	_menu.refresh()
	var widest := _menu._buttons["intimidate"] as Button
	assert_str(widest.text).is_equal("Intimidate (100/100)")
	assert_float(widest.get_combined_minimum_size().x).is_equal_approx(
		_plain_min_x(widest.text) + VerbMarkButton.RESERVE_PX + VerbCostChip.RESERVE_PX, 0.01
	)
	assert_float(StatusSupport.row_natural_width(_menu._social_row)).is_less_equal(line)


func test_each_infused_button_shows_its_verbs_mark_and_its_word() -> void:
	TestSupport.grant_to(_player, [EffectSupport.strike_effect("heat")])
	_show()
	var button := _menu._buttons["strike+heat"] as Button
	var marks := _marks_of(button)
	assert_int(marks.size()).is_equal(1)
	assert_str(marks[0].mark_key).is_equal(
		_marks_of(_menu._buttons["strike"] as Button)[0].mark_key
	)
	assert_str(marks[0].mark_key).is_equal("strike")
	assert_int(marks[0].mark_px).is_equal(16)
	assert_str(button.text).is_equal(Infusion.label("strike", "heat"))
	_menu._toggle_social()
	_show()
	for verb: String in BattleActionMenu.SOCIAL_ACTIONS:
		var social := _menu._buttons["%s+heat" % verb] as Button
		var social_marks := _marks_of(social)
		assert_int(social_marks.size()).override_failure_message(verb).is_equal(1)
		assert_str(social_marks[0].mark_key).is_equal(verb)
	for damage_type: String in ["chill", "shock"]:
		_grant(damage_type)
	_grant("heat")
	_show()
	assert_int(_infused_keys().size()).is_equal(12)
	assert_int(_all_marks(_infused_container(), []).size()).is_equal(12)


func test_infused_marks_survive_a_rebuild_on_sync_and_leave_no_orphan() -> void:
	_grant("heat")
	_show()
	_check_infused_marks()
	_menu._toggle_social()
	_show()
	_check_infused_marks()
	_menu._toggle_social(false)
	_show()
	_check_infused_marks()
	_grant("chill")
	_show()
	_check_infused_marks()
	assert_int(_infused_keys().size()).is_equal(2)


func _check_infused_marks() -> void:
	for key: String in _infused_keys():
		var marks := _marks_of(_menu._buttons[key] as Button)
		assert_int(marks.size()).override_failure_message(key).is_equal(1)
		assert_str(marks[0].mark_key).is_equal(key.split("+")[0])
	var under := _all_marks(_infused_container(), [])
	assert_int(under.size()).is_equal(_infused_keys().size())
	for mark: VerbMark in under:
		var parent := mark.get_parent() as Button
		assert_object(parent).is_not_null()
		assert_str(parent.text).is_not_empty()


func test_infused_marks_add_no_type_modifier_and_leave_the_cost_styling_alone() -> void:
	TestSupport.set_pools(_player, 150.0, 5.0)
	_grant("heat")
	_show()
	var button := _menu._buttons["strike+heat"] as Button
	var marks := _marks_of(button)
	assert_int(marks.size()).is_equal(1)
	var key := marks[0].mark_key
	assert_bool(ContractLoader.verbs().has(key)).is_true()
	assert_array(MarkCatalog.strokes_for(key)).is_equal(
		MarkCatalog.strokes_for(_marks_of(_menu._buttons[key] as Button)[0].mark_key)
	)
	assert_object(marks[0].ink).is_equal(UITokens.INK)
	assert_str(button.text).ends_with(BattleInfusionButtons.HINT_MARK)
	assert_object(button.get_theme_color("font_color")).is_equal(BattleInfusionButtons.HINT_COLOR)
	assert_int(_marks_of(button).size()).is_equal(1)
	assert_object(marks[0].ink).is_equal(UITokens.INK)
	TestSupport.set_pools(_player, 150.0, 100.0)
	_show()
	assert_bool(button.has_theme_color_override("font_color")).is_false()
	assert_int(_marks_of(button).size()).is_equal(1)
	button.disabled = true
	marks[0]._process(0.0)
	assert_object(marks[0].ink).is_equal(UITokens.INK_DISABLED)


func test_infused_rows_still_fit_with_the_mark() -> void:
	TestSupport.set_pools(_player, 150.0, 0.0)
	for damage_type: String in ["heat", "chill", "shock"]:
		_grant(damage_type)
	_show()
	_menu._toggle_social()
	_show()
	assert_int(_infused_keys().size()).is_equal(12)
	for key: String in _infused_keys():
		var button := _menu._buttons[key] as Button
		assert_str(button.text).ends_with(BattleInfusionButtons.HINT_MARK)
		assert_float(button.get_combined_minimum_size().x).is_less_equal(
			BattleInfusionButtons.BUTTON_WIDTH_PX
		)
	StatusSupport.assert_infused_line(self, _menu)


func _touch_actions() -> Array:
	var actions: Array = []
	actions.append_array(TouchControls.BUTTON_ACTIONS)
	actions.append_array(TouchControls.SOCIAL_ACTIONS)
	actions.append_array(TouchControls.DOWNED_BUTTON_ACTIONS)
	actions.append_array([TouchControls.ANSWER_ACTION, TouchInfusion.ACTION, TouchHold.ACTION])
	return actions


func test_touch_marks_follow_the_verb_buttons() -> void:
	var verbs: Array = ContractLoader.verbs()
	var marked := 0
	for action: String in _touch_actions():
		var expected := action if verbs.has(action) else ""
		(
			assert_str(TouchVerbMarks.mark_key(action, action))
			. override_failure_message(action)
			. is_equal(expected)
		)
		# Never alone: a circle with no word gets no mark.
		assert_str(TouchVerbMarks.mark_key(action, "")).is_empty()
		marked += 1 if not expected.is_empty() else 0
	assert_int(marked).is_greater_equal(BattleActionMenu.MAIN_ACTIONS.size())


func test_a_touch_circle_paints_its_verbs_mark_and_nothing_for_a_non_verb() -> void:
	var verb: String = ContractLoader.verbs()[0]
	assert_array(TouchVerbMarks.mark_strokes(verb, verb)).is_equal(MarkCatalog.strokes_for(verb))
	assert_array(TouchVerbMarks.mark_strokes(verb, "")).is_empty()
	assert_array(TouchVerbMarks.mark_strokes("talk", "talk")).is_empty()


## Both circle loops draw through the mark helper. Headless Godot cannot read pixels, so the
## wiring is pinned at the source: a call back to the bare label helper would drop the marks.
func test_touch_controls_draws_every_circle_through_the_mark_helper() -> void:
	var text := FileAccess.get_file_as_string("res://ui/touch_controls.gd")
	assert_int(text.count("TouchVerbMarks.draw_button(")).is_equal(2)
	assert_int(text.count("TouchInfusion.draw_label(")).is_equal(0)


func test_the_touch_mark_sits_inside_its_circle_and_above_the_word() -> void:
	var center := Vector2(300.0, 200.0)
	var rect := TouchVerbMarks.mark_rect(center)
	assert_vector(rect.size).is_equal(Vector2(24.0, 24.0))
	for corner: Vector2 in [
		rect.position,
		Vector2(rect.end.x, rect.position.y),
		Vector2(rect.position.x, rect.end.y),
		rect.end
	]:
		assert_float(corner.distance_to(center)).is_less_equal(TouchControls.BUTTON_RADIUS_PX)
	assert_float(center.y - rect.end.y).is_greater_equal(TouchVerbMarks.LABEL_CLEARANCE_PX)
	var tagged_top := center.y - TouchInfusion.TAG_OFFSET_PX - TouchControls.LABEL_FONT_SIZE * 0.5
	assert_float(rect.end.y).is_less(tagged_top)
	assert_float(rect.get_center().x).is_equal_approx(center.x, 0.01)


## At a compact cluster scale (#1166) the mark shrinks with its circle, to the sigil's smallest
## size and no further, and its far corner stays inside the scaled circle.
func test_a_scaled_touch_mark_shrinks_to_the_smallest_size_and_stays_inside_its_circle() -> void:
	var center := Vector2(300.0, 200.0)
	var scale := 572.0 / 908.0
	var rect := TouchVerbMarks.mark_rect(center, scale)
	assert_vector(rect.size).is_equal(Vector2(16.0, 16.0))
	assert_float(rect.get_center().x).is_equal_approx(center.x, 0.01)
	assert_float(center.y - rect.end.y).is_equal_approx(TouchVerbMarks.LABEL_CLEARANCE_PX, 0.01)
	var far := Vector2(rect.position.x, rect.position.y).distance_to(center)
	assert_float(far).is_less(TouchControls.BUTTON_RADIUS_PX * scale)
	assert_vector(TouchVerbMarks.mark_rect(center, 1.0).size).is_equal(Vector2(24.0, 24.0))
	assert_vector(TouchVerbMarks.mark_rect(center, 0.9).size).is_equal(
		Vector2(24.0 * 0.9, 24.0 * 0.9)
	)
	assert_vector(TouchVerbMarks.mark_rect(center, 0.5).size).is_equal(Vector2(16.0, 16.0))


## A control that draws one circle's label through `TouchVerbMarks.draw_button`, recording the
## words it was asked to put down, so the word is proven to survive the mark.
class DrawProbe:
	extends Control
	var action := ""
	var label := ""
	var armed := ""
	var words: Array = []

	func _draw() -> void:
		var record := func(_font: Font, _center: Vector2, text: String) -> void: words.append(text)
		TouchVerbMarks.draw_button(
			self, ThemeDB.fallback_font, Vector2(100.0, 100.0), action, label, armed, record
		)


func test_draw_button_always_draws_the_word_and_the_tag() -> void:
	var probe: DrawProbe = auto_free(DrawProbe.new())
	probe.action = "strike"
	probe.label = "strike"
	probe.armed = "heat"
	add_child(probe)
	await await_idle_frame()
	assert_array(probe.words).is_equal(["strike", "+heat"])
	var plain: DrawProbe = auto_free(DrawProbe.new())
	plain.action = "talk"
	plain.label = "talk"
	add_child(plain)
	await await_idle_frame()
	assert_array(plain.words).is_equal(["talk"])
