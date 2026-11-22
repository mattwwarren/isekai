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
	# #1190: the bar fits its line to the preview cap, and an unsized 64x64 menu's cap is only
	# "fires: none" wide. Every case reads the bar at the width the game ships at.
	_menu._fit_to(SIZES[0])
	_arena.turn_controller.begin_battle(_player)


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _grant(skill_id: String, trigger := "dodge_burst", mana := 0.0) -> void:
	(
		assert_bool(
			EffectSupport.grant_costed(
				_player, skill_id, [EffectSupport.range_effect(1.0)], mana, trigger
			)
		)
		. is_true()
	)


## Grants one skill per `specs` entry `[name, trigger, mana]`, ids `skill:b<index>`, then names
## them in ledger order, the way the #1172 captures were staged.
func _grant_named(specs: Array) -> void:
	for index in specs.size():
		var spec: Array = specs[index]
		_grant("skill:b%d" % index, spec[1], spec[2])
	var names := {}
	for index in specs.size():
		names["skill:b%d" % index] = specs[index][0]
	for entry: Dictionary in SkillLedger.skills_for(_player.actor_id):
		entry["name"] = names[str(entry["id"])]


## The #1172 playtest's states, by name (`docs/playtests/2026-11-18-1172-fire-why.md`).
func _stage(state: String) -> void:
	match state:
		"not_armed":
			for _index in 4:
				TestSupport.resolve_dodge(_player)
			assert_bool(EffectSupport.seed_hand(_arena, _player, 1)).is_true()
			_grant_named(
				[
					["Ember Step", "dodge_burst", 0.0],
					["Cold Snap", "dodge_burst", 0.0],
					["Gale Veil", "dodge_burst", 0.0],
					["Stone Hide", "dodge_burst", 0.0],
				]
			)
		"no_mana":
			for _index in 4:
				TestSupport.resolve_dodge(_player)
			assert_bool(EffectSupport.seed_hand(_arena, _player, 16)).is_true()
			_grant_named(
				[
					["Ember Step", "dodge_burst", 60.0],
					["Cold Snap", "dodge_burst", 60.0],
					["Gale Veil", "dodge_burst", 10.0],
				]
			)
			TestSupport.set_pools(_player, 100.0, 100.0)
		"next_turn":
			assert_bool(EffectSupport.seed_hand(_arena, _player, 6)).is_true()
			_grant_named([["Ember Step", "dodge_burst", 0.0]])
			for _index in 3:
				TestSupport.resolve_dodge(_player)
		"not_yet":
			assert_bool(EffectSupport.seed_hand(_arena, _player, 6)).is_true()
			_grant_named(
				[["Ember Step", "dodge_then_strike", 0.0], ["Cold Snap", "dodge_burst", 0.0]]
			)
			TestSupport.resolve_dodge(_player)
		"many":
			for _index in 4:
				TestSupport.resolve_dodge(_player)
			assert_bool(EffectSupport.seed_hand(_arena, _player, 16)).is_true()
			TestSupport.set_pools(_player, 100.0, 100.0)
			_grant_named(
				[
					["Ember Step", "dodge_burst", 60.0],
					["Cold Snap", "dodge_burst", 60.0],
					["Gale Veil", "dodge_then_strike", 0.0],
					["Stone Hide", "dodge_burst", 0.0],
					["Iron Lung", "dodge_burst", 0.0],
					["Fox Breath", "dodge_burst", 0.0],
					["Moth Wing", "dodge_burst", 0.0],
				]
			)


## The bar label's own font measure, or an invalid Callable when the text server cannot measure.
func _label_measure() -> Callable:
	var measure := func(s: String) -> float: return _menu._text_width(_preview(), s)
	if float(measure.call("W")) <= 0.0:
		return Callable()
	return measure


## What the label shows: its text clipped to the preview cap the way the label tail-clips it.
func _visible(measure: Callable) -> String:
	return TouchLayout.status_text(_text(), _menu._preview_room(), measure)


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


## #1190: at 1152x648 every #1172 line still fits, so each is today's full form, byte for byte,
## and the tooltip is the full list.
func _assert_full_form_at_1152(state: String) -> void:
	_stage(state)
	_show()
	var rows := FirePreview.why(_player, true)
	assert_array(rows).is_not_empty()
	assert_str(_text()).is_equal(FirePreview.line_with_why(FirePreview.read(_player), false, rows))
	assert_str(_preview().tooltip_text).is_equal(FirePreview.why_tooltip(rows))


func test_the_not_armed_line_keeps_its_full_form_at_1152x648() -> void:
	_assert_full_form_at_1152("not_armed")


func test_the_no_mana_line_keeps_its_full_form_at_1152x648() -> void:
	_assert_full_form_at_1152("no_mana")


func test_the_next_turn_line_keeps_its_full_form_at_1152x648() -> void:
	_assert_full_form_at_1152("next_turn")


func test_the_not_yet_line_keeps_its_full_form_at_1152x648() -> void:
	_assert_full_form_at_1152("not_yet")
	assert_str(_text()).contains("needs strike")


func test_the_six_reason_line_keeps_its_full_form_at_1152x648() -> void:
	_assert_full_form_at_1152("many")
	assert_int(FirePreview.why(_player, true).size()).is_equal(6)


## `visible` holds `segment` whole: nothing of the reason word is cut after it.
func _assert_whole(visible: String, segment: String) -> void:
	var at := visible.find(segment)
	assert_int(at).override_failure_message("%s not whole in %s" % [segment, visible]).is_not_equal(
		-1
	)
	var tail := visible.substr(at + segment.length())
	assert_bool(tail.is_empty() or tail.begins_with(FirePreview.WHY_SEP)).is_true()


## #1190: at 1024x768 the six-reason line no longer fits, so the count and the first short
## reason lead and survive the clip. The tooltip keeps the full six lines.
func test_the_six_reason_line_keeps_its_count_and_short_reason_whole_at_1024x768() -> void:
	_menu._fit_to(SIZES[1])
	_stage("many")
	_show()
	var measure := _label_measure()
	if not measure.is_valid():
		push_warning("text server cannot measure; the fit case stood down, nothing was measured")
		return
	var rows := FirePreview.why(_player, true)
	assert_int(rows.size()).is_equal(6)

	_assert_whole(_visible(measure), "+5 · " + FirePreview.short_text(rows[0]))
	assert_str(_preview().tooltip_text).is_equal(FirePreview.why_tooltip(rows))
	assert_int(_preview().tooltip_text.split("\n").size()).is_equal(6)


## #1190: the 1024x768 capture where "Gale Veil:…" clipped: the reason now reads whole.
func test_the_not_armed_reason_reads_whole_beside_two_firing_skills_at_1024x768() -> void:
	_menu._fit_to(SIZES[1])
	_stage("not_armed")
	_show()
	var measure := _label_measure()
	if not measure.is_valid():
		push_warning("text server cannot measure; the fit case stood down, nothing was measured")
		return
	var rows := FirePreview.why(_player, true)
	assert_str(str(rows[0]["name"])).is_equal("Gale Veil")

	_assert_whole(_visible(measure), "+1 · Gale Veil: unarmed")


## #1190: given a room and a measure, the touch suffix fits its line too: count-first while it
## fits, reason-first when it does not, and the old strings when it gets neither.
func test_the_touch_suffix_fits_its_line_to_the_room_it_is_given() -> void:
	var measure: Callable = func(s: String) -> float: return float(s.length()) * 8.0
	var selector := InfusionSelector.new()
	_grant(A)
	_grant(B)
	TestSupport.resolve_dodge(_player)
	TestSupport.resolve_dodge(_player)
	var base := FirePreview.line(FirePreview.read(_player), false)
	var segment := "+1 · Tide Step: not yet"
	var tier_two := base + FirePreview.WHY_SEP + segment
	var room: float = measure.call(FirePreview.WHY_SEP + tier_two)

	assert_str(TouchHold.status_suffix(_player, selector, true, room, measure)).is_equal(
		FirePreview.WHY_SEP + tier_two
	)
	assert_str(TouchHold.status_suffix(_player, selector, true, room - 1.0, measure)).is_equal(
		FirePreview.WHY_SEP + segment + FirePreview.WHY_SEP + base
	)
	# Less room than the leader itself still fits: reason-first, never the widest form.
	assert_str(TouchHold.status_suffix(_player, selector, true, 8.0, measure)).is_equal(
		FirePreview.WHY_SEP + segment + FirePreview.WHY_SEP + base
	)
	assert_str(TouchHold.status_suffix(_player, selector, true)).ends_with(
		"trigger not met yet +1 more"
	)
	assert_str(TouchHold.status_suffix(_player, selector, true, 1.0e6, measure)).ends_with(
		"trigger not met yet +1 more"
	)
