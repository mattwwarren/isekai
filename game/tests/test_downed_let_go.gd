extends GdUnitTestSuite

# The downed panel's fifth answer (RFC 0007 B3, D-DEATH): let go names the one
# skill the body keeps — any it holds, a worn one included — or none, pays
# nothing and dies. Split out of `test_downed_panel.gd`, whose paid options and
# payer row stay there; every surface here is the same panel, touch row and
# resolver that suite drives. The #348 cases, where a skill whose id reads like
# a payer ("scar", "hp_max") must stay a skill, live here too: the panel suite is
# at gdlint's file-length ceiling.

var _arena: Arena
var _player: PlayerActor
var _panel_frames: Array = []


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_panel_frames = []
	EventSink.panel_resolved_submitted.connect(_record_panel)
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO


func after_test() -> void:
	EventSink.panel_resolved_submitted.disconnect(_record_panel)
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## Let go with a skill named: the row parked on a skill names the one it keeps.
## It pays nothing, reports one `panel_resolved` frame shaped like the captured
## fixture — no payer, no skill id — and the body dies with that skill stamped
## as the one it keeps.
func test_let_go_with_a_skill_named_reports_a_free_frame_and_dies_keeping_it() -> void:
	_grant("skill:tide", 30.0)
	_grant("skill:ember", 12.0)
	TestSupport.down_player(self, _player, 88.0)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	assert_bool(panel.button_for(DownedResolver.LET_GO).disabled).is_false()

	(
		panel
		. source_button_for(
			DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "skill:tide")
		)
		. pressed
		. emit()
	)
	panel.button_for(DownedResolver.LET_GO).pressed.emit()

	assert_int(_panel_frames.size()).is_equal(1)
	var frame: Dictionary = _panel_frames[-1]
	assert_str(str(frame["option"])).is_equal("let_go")
	assert_str(str(frame["outcome"])).is_equal("success")
	assert_float(float(frame["cost"])).is_equal_approx(0.0, 0.001)
	assert_float(float(frame["hp_max"])).is_equal_approx(88.0, 0.001)
	(
		assert_bool(frame.has("paid_with") or frame.has("skill_id"))
		. override_failure_message("a let_go frame names a payer, but letting go pays nothing")
		. is_false()
	)
	assert_array(ContractLoader.validate("panel_resolved", frame)).is_empty()
	var wrapped := {"type": "panel_resolved", "seq": 1, "payload": frame}
	assert_array(ContractLoader.validate("link_message", wrapped)).is_empty()
	assert_bool(_player.is_downed).is_false()
	assert_bool(_player.is_dead).is_true()
	assert_array(_player._pending_death_kept_skill_ids).is_equal(PackedStringArray(["skill:tide"]))
	assert_bool(_player._pending_death_was_let_go).is_true()


## Let go with nothing named: the row parked on the ceiling (or a scar) names no
## skill, which is as legal a let go as naming one — the body keeps nothing.
func test_let_go_with_nothing_named_dies_keeping_nothing() -> void:
	_grant("skill:tide", 30.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)

	panel._unhandled_input(_let_go_key())

	assert_int(_panel_frames.size()).is_equal(1)
	assert_str(str(_panel_frames[-1]["option"])).is_equal("let_go")
	assert_bool(_player.is_dead).is_true()
	assert_array(_player._pending_death_kept_skill_ids).is_empty()
	assert_float(_player.hp_max).is_equal_approx(TestSupport.ROOMY_CEILING, 0.001)


## A skill named on let go must be one the body holds; any proficiency counts,
## zero included, but a stranger's or an unknown name is refused like every
## other invalid downed request — no frame, no death.
func test_let_go_naming_a_skill_the_body_does_not_hold_is_a_no_op() -> void:
	SkillLedger.apply_grant("player:other", TestSupport.make_skill({"id": "skill:theirs"}))
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)

	_arena.turn_controller.request_downed_action(
		_player.actor_id, DownedResolver.LET_GO, "", "", PackedStringArray(["skill:theirs"])
	)

	assert_array(_panel_frames).is_empty()
	assert_bool(_player.is_downed).is_true()
	assert_bool(_player.is_dead).is_false()

	_grant("skill:worn", 0.0)
	_arena.turn_controller.request_downed_action(
		_player.actor_id, DownedResolver.LET_GO, "", "", PackedStringArray(["skill:worn"])
	)

	assert_int(_panel_frames.size()).is_equal(1)
	assert_bool(_player.is_dead).is_true()
	assert_array(_player._pending_death_kept_skill_ids).is_equal(PackedStringArray(["skill:worn"]))


## A skill worn to zero is still the body's to keep, so the panel's own row
## offers it, and the keyboard reaches it: the cycle key parks the row on it and
## the let go key keeps it. Parked there, it pays for nothing — every paid option
## is greyed — so naming it to keep never makes it a payer.
func test_the_panel_keeps_a_zero_proficiency_skill_named_on_its_row() -> void:
	_grant("skill:tide", 30.0)
	_grant("skill:worn", 0.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	(
		assert_array(panel.source_entries())
		. is_equal(
			[
				DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_DEFAULT),
				DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SCAR),
				DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "skill:tide"),
				DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "skill:worn"),
			]
		)
	)

	var cycle := InputEventKey.new()
	cycle.pressed = true
	cycle.physical_keycode = DownedPanel.CYCLE_SOURCE_KEY
	for _press: int in 3:
		panel._unhandled_input(cycle)
		panel._process(0.0)
	(
		assert_bool(
			(
				panel
				. source_button_for(
					DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "skill:worn")
				)
				. button_pressed
			)
		)
		. is_true()
	)
	for option: String in DownedResolver.OPTIONS:
		(
			assert_bool(panel.button_for(option).disabled)
			. override_failure_message("%s is offered with a worn skill as its payer" % option)
			. is_equal(option != DownedResolver.LET_GO)
		)

	panel._unhandled_input(_let_go_key())

	assert_int(_panel_frames.size()).is_equal(1)
	assert_str(str(_panel_frames[-1]["option"])).is_equal("let_go")
	assert_bool(_player.is_dead).is_true()
	assert_array(_player._pending_death_kept_skill_ids).is_equal(PackedStringArray(["skill:worn"]))


## The touch surface's row offers the same worn skill, and a tap on it then on
## let go keeps it through the same request the panel sends.
func test_the_touch_row_keeps_a_zero_proficiency_skill() -> void:
	_grant("skill:worn", 0.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var controls := _touch_controls()
	(
		assert_array(controls._downed_source_actions())
		. is_equal(
			[
				DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_DEFAULT),
				DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SCAR),
				DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "skill:worn"),
			]
		)
	)

	_tap(
		controls.downed_source_button_center(
			DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "skill:worn")
		)
	)
	assert_bool(controls._downed_option_payable("struggle")).is_false()
	_tap(controls.button_center(DownedResolver.LET_GO))

	assert_int(_panel_frames.size()).is_equal(1)
	assert_str(str(_panel_frames[-1]["option"])).is_equal("let_go")
	assert_bool(_player.is_dead).is_true()
	assert_array(_player._pending_death_kept_skill_ids).is_equal(PackedStringArray(["skill:worn"]))


## The touch surface offers let go as its fifth button and forwards the payer
## row's skill as the one kept, through the same request the panel sends.
func test_the_touch_let_go_button_forwards_the_skill_on_the_payer_row() -> void:
	_grant("skill:tide", 30.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var controls := _touch_controls()
	assert_bool(controls.visible_button_actions().has(DownedResolver.LET_GO)).is_true()

	_tap(
		controls.downed_source_button_center(
			DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "skill:tide")
		)
	)
	_tap(controls.button_center(DownedResolver.LET_GO))

	assert_int(_panel_frames.size()).is_equal(1)
	assert_str(str(_panel_frames[-1]["option"])).is_equal("let_go")
	assert_bool(_player.is_dead).is_true()
	assert_array(_player._pending_death_kept_skill_ids).is_equal(PackedStringArray(["skill:tide"]))


## #348: a skill whose id is "scar" is a skill, so letting go on its entry keeps
## it, while letting go on the real scar entry keeps nothing.
func test_let_go_keeps_a_skill_named_scar_not_nothing() -> void:
	_grant("scar", 30.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)

	(
		panel
		. source_button_for(DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "scar"))
		. pressed
		. emit()
	)
	panel.button_for(DownedResolver.LET_GO).pressed.emit()

	assert_int(_panel_frames.size()).is_equal(1)
	assert_bool(_player.is_dead).is_true()
	assert_array(_player._pending_death_kept_skill_ids).is_equal(PackedStringArray(["scar"]))
	assert_bool(_panel_frames[-1].has("paid_with") or _panel_frames[-1].has("skill_id")).is_false()


func test_let_go_on_the_real_scar_entry_keeps_nothing_beside_a_skill_named_scar() -> void:
	_grant("scar", 30.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)

	(
		panel
		. source_button_for(DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SCAR))
		. pressed
		. emit()
	)
	panel.button_for(DownedResolver.LET_GO).pressed.emit()

	assert_int(_panel_frames.size()).is_equal(1)
	assert_bool(_player.is_dead).is_true()
	assert_array(_player._pending_death_kept_skill_ids).is_empty()
	assert_bool(_panel_frames[-1].has("paid_with") or _panel_frames[-1].has("skill_id")).is_false()


## #348: a skill's id is the model's to name, so one called "scar" or "hp_max"
## must stay a skill entry — the typed entry carries the payer as a field instead
## of inferring it from the string, and nothing is aliased to a real payer.
func test_a_skill_id_that_names_a_payer_never_aliases_it() -> void:
	var ids: Array[String] = ["scar", "hp_max", "skill"]
	var entries := DownedResolver.source_entries(ids)

	assert_int(entries.size()).is_equal(5)
	assert_dict(entries[0]).is_equal(DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_DEFAULT))
	assert_dict(entries[1]).is_equal(DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SCAR))
	assert_str(DownedResolver.source_of_entry(entries[1])).is_equal(
		ContractLinkChecks.PAID_WITH_SCAR
	)
	assert_str(DownedResolver.skill_id_of_entry(entries[1])).is_empty()
	for index: int in range(2, 5):
		assert_str(DownedResolver.source_of_entry(entries[index])).is_equal(
			ContractLinkChecks.PAID_WITH_SKILL
		)
		assert_str(DownedResolver.skill_id_of_entry(entries[index])).is_equal(ids[index - 2])
	for first: int in entries.size():
		for second: int in range(first + 1, entries.size()):
			(
				assert_bool(entries[first] == entries[second])
				. override_failure_message(
					"entries %d and %d are equal: %s" % [first, second, str(entries[first])]
				)
				. is_false()
			)
	assert_int(entries.find(DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SCAR))).is_equal(
		1
	)
	(
		assert_int(
			entries.find(DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "scar"))
		)
		. is_equal(2)
	)


## The panel half of #348: a skill named "scar" gets its own button, is labelled
## as the skill it is, pays as a skill (proficiency, not a scar), and the real
## scar entry beside it still pays as a scar.
func test_a_skill_named_scar_pays_as_a_skill_and_the_real_scar_still_pays_as_a_scar() -> void:
	var params := _player.downed_panel_params
	params.struggle_chance = 0.0
	params.ratchet_floor = 0.0
	var skill := TestSupport.make_skill({"id": "scar", "name": "Quiet Fire", "proficiency": 40.0})
	assert_bool(SkillLedger.apply_grant(_player.actor_id, skill)).is_true()
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	var ceiling_entry := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_DEFAULT)
	var scar_entry := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SCAR)
	var skill_entry := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "scar")

	assert_int(panel.source_entries().size()).is_equal(3)
	var buttons: Array[Button] = [
		panel.source_button_for(ceiling_entry),
		panel.source_button_for(scar_entry),
		panel.source_button_for(skill_entry),
	]
	for index: int in buttons.size():
		assert_object(buttons[index]).is_not_null()
		for other: int in range(index + 1, buttons.size()):
			assert_bool(buttons[index] == buttons[other]).is_false()
	assert_str(panel._entry_label(scar_entry)).is_equal("Scar")
	assert_str(panel._entry_label(skill_entry)).contains("Quiet Fire")
	assert_str(panel._entry_label(skill_entry)).is_not_equal("Scar")

	var scars_before := _arena.run_state.scars
	buttons[2].pressed.emit()
	panel._process(0.0)
	panel.button_for("struggle").pressed.emit()

	assert_int(_panel_frames.size()).is_equal(1)
	assert_str(str(_panel_frames[-1]["paid_with"])).is_equal(ContractLinkChecks.PAID_WITH_SKILL)
	assert_str(str(_panel_frames[-1]["skill_id"])).is_equal("scar")
	assert_float(float(SkillLedger.skills_for(_player.actor_id)[0]["proficiency"])).is_less(40.0)
	assert_int(_arena.run_state.scars).is_equal(scars_before)
	assert_float(_player.hp_max).is_equal_approx(TestSupport.ROOMY_CEILING, 0.001)

	var proficiency_before := float(SkillLedger.skills_for(_player.actor_id)[0]["proficiency"])
	assert_bool(_player.is_downed).is_true()
	panel._process(0.0)
	buttons = [
		panel.source_button_for(ceiling_entry),
		panel.source_button_for(scar_entry),
		panel.source_button_for(skill_entry),
	]
	buttons[1].pressed.emit()
	panel._process(0.0)
	panel.button_for("struggle").pressed.emit()

	assert_int(_panel_frames.size()).is_equal(2)
	assert_str(str(_panel_frames[-1]["paid_with"])).is_equal(ContractLinkChecks.PAID_WITH_SCAR)
	assert_bool(_panel_frames[-1].has("skill_id")).is_false()
	assert_int(_arena.run_state.scars).is_equal(scars_before + 1)
	assert_float(float(SkillLedger.skills_for(_player.actor_id)[0]["proficiency"])).is_equal_approx(
		proficiency_before, 0.001
	)


## A skill named "hp_max" must not read as the ceiling: selecting it makes the
## skill the payer, so an option the ceiling cannot cover is payable, and the
## ceiling is left alone when it pays.
func test_a_skill_named_hp_max_pays_as_a_skill_not_the_ceiling() -> void:
	var params := _player.downed_panel_params
	params.aggress_cost = 50.0
	params.aggress_chance = 0.0
	_grant("hp_max", 40.0)
	TestSupport.down_player(self, _player, 40.0)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	var ceiling_entry := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_DEFAULT)
	var skill_entry := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "hp_max")

	panel.source_button_for(skill_entry).pressed.emit()
	panel._process(0.0)
	assert_bool(panel.button_for("aggress").disabled).is_false()
	assert_str(panel._selected_source).is_equal(ContractLinkChecks.PAID_WITH_SKILL)
	assert_str(panel._selected_skill_id).is_equal("hp_max")

	panel.source_button_for(ceiling_entry).pressed.emit()
	panel._process(0.0)
	assert_bool(panel.button_for("aggress").disabled).is_true()

	panel.source_button_for(skill_entry).pressed.emit()
	panel._process(0.0)
	panel.button_for("aggress").pressed.emit()

	assert_int(_panel_frames.size()).is_equal(1)
	assert_str(str(_panel_frames[-1]["paid_with"])).is_equal(ContractLinkChecks.PAID_WITH_SKILL)
	assert_str(str(_panel_frames[-1]["skill_id"])).is_equal("hp_max")
	assert_float(_player.hp_max).is_equal_approx(40.0, 0.001)


## The cycle key walks the row one entry at a time, so a skill named "scar" is
## its own stop after the real scar, not skipped or looped back to it (#348).
func test_the_cycle_key_walks_a_skill_named_scar_after_the_real_scar() -> void:
	_grant("scar", 30.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	var scar_entry := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SCAR)
	var skill_entry := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "scar")
	var cycle := InputEventKey.new()
	cycle.pressed = true
	cycle.physical_keycode = DownedPanel.CYCLE_SOURCE_KEY

	panel._unhandled_input(cycle)
	panel._process(0.0)
	assert_str(panel._selected_source).is_equal(ContractLinkChecks.PAID_WITH_SCAR)
	assert_bool(panel.source_button_for(scar_entry).button_pressed).is_true()
	assert_bool(panel.source_button_for(skill_entry).button_pressed).is_false()

	panel._unhandled_input(cycle)
	panel._process(0.0)
	assert_str(panel._selected_source).is_equal(ContractLinkChecks.PAID_WITH_SKILL)
	assert_bool(panel.source_button_for(skill_entry).button_pressed).is_true()
	assert_bool(panel.source_button_for(scar_entry).button_pressed).is_false()

	panel._unhandled_input(cycle)
	panel._process(0.0)
	assert_str(panel._selected_source).is_equal(ContractLinkChecks.PAID_WITH_DEFAULT)


func _grant(skill_id: String, proficiency: float) -> void:
	var skill := TestSupport.make_skill({"id": skill_id, "proficiency": proficiency})
	assert_bool(SkillLedger.apply_grant(_player.actor_id, skill)).is_true()


## The number key let go sits on — its place in the contract's order (D-INPUT).
func _let_go_key() -> InputEventKey:
	var key := InputEventKey.new()
	key.pressed = true
	key.physical_keycode = KEY_1 + DownedResolver.OPTIONS.find(DownedResolver.LET_GO)
	return key


func _touch_controls() -> TouchControls:
	var controls: TouchControls = auto_free(TouchControls.new())
	add_child(controls)
	controls.size = Vector2(1152.0, 648.0)
	controls.player = _player
	return controls


func _tap(at: Vector2) -> void:
	var touch := InputEventScreenTouch.new()
	touch.index = 0
	touch.position = at
	touch.pressed = true
	get_viewport().push_input(touch)
	touch.pressed = false
	get_viewport().push_input(touch)


func _record_panel(payload: Dictionary) -> void:
	_panel_frames.append(payload)
