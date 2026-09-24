extends GdUnitTestSuite

# The downed panel's fifth answer (RFC 0007 B3, D-DEATH): let go names the one
# skill the body keeps — any it holds, a worn one included — or none, pays
# nothing and dies. Split out of `test_downed_panel.gd`, whose paid options and
# payer row stay there; every surface here is the same panel, touch row and
# resolver that suite drives.

## Ceiling a fixture starts from when it wants room for many spends.
const _ROOMY_CEILING := 1000.0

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

	panel.source_button_for("skill:tide").pressed.emit()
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
	assert_str(_player._pending_death_kept_skill_id).is_equal("skill:tide")
	assert_bool(_player._pending_death_was_let_go).is_true()


## Let go with nothing named: the row parked on the ceiling (or a scar) names no
## skill, which is as legal a let go as naming one — the body keeps nothing.
func test_let_go_with_nothing_named_dies_keeping_nothing() -> void:
	_grant("skill:tide", 30.0)
	TestSupport.down_player(self, _player, _ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)

	panel._unhandled_input(_let_go_key())

	assert_int(_panel_frames.size()).is_equal(1)
	assert_str(str(_panel_frames[-1]["option"])).is_equal("let_go")
	assert_bool(_player.is_dead).is_true()
	assert_str(_player._pending_death_kept_skill_id).is_empty()
	assert_float(_player.hp_max).is_equal_approx(_ROOMY_CEILING, 0.001)


## A skill named on let go must be one the body holds; any proficiency counts,
## zero included, but a stranger's or an unknown name is refused like every
## other invalid downed request — no frame, no death.
func test_let_go_naming_a_skill_the_body_does_not_hold_is_a_no_op() -> void:
	SkillLedger.apply_grant("player:other", TestSupport.make_skill({"id": "skill:theirs"}))
	TestSupport.down_player(self, _player, _ROOMY_CEILING)

	_arena.turn_controller.request_downed_action(
		_player.actor_id, DownedResolver.LET_GO, ContractLinkChecks.PAID_WITH_SKILL, "skill:theirs"
	)

	assert_array(_panel_frames).is_empty()
	assert_bool(_player.is_downed).is_true()
	assert_bool(_player.is_dead).is_false()

	_grant("skill:worn", 0.0)
	_arena.turn_controller.request_downed_action(
		_player.actor_id, DownedResolver.LET_GO, ContractLinkChecks.PAID_WITH_SKILL, "skill:worn"
	)

	assert_int(_panel_frames.size()).is_equal(1)
	assert_bool(_player.is_dead).is_true()
	assert_str(_player._pending_death_kept_skill_id).is_equal("skill:worn")


## A skill worn to zero is still the body's to keep, so the panel's own row
## offers it, and the keyboard reaches it: the cycle key parks the row on it and
## the let go key keeps it. Parked there, it pays for nothing — every paid option
## is greyed — so naming it to keep never makes it a payer.
func test_the_panel_keeps_a_zero_proficiency_skill_named_on_its_row() -> void:
	_grant("skill:tide", 30.0)
	_grant("skill:worn", 0.0)
	TestSupport.down_player(self, _player, _ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	assert_array(panel.source_entries()).is_equal(["hp_max", "scar", "skill:tide", "skill:worn"])

	var cycle := InputEventKey.new()
	cycle.pressed = true
	cycle.physical_keycode = DownedPanel.CYCLE_SOURCE_KEY
	for _press: int in 3:
		panel._unhandled_input(cycle)
		panel._process(0.0)
	assert_bool(panel.source_button_for("skill:worn").button_pressed).is_true()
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
	assert_str(_player._pending_death_kept_skill_id).is_equal("skill:worn")


## The touch surface's row offers the same worn skill, and a tap on it then on
## let go keeps it through the same request the panel sends.
func test_the_touch_row_keeps_a_zero_proficiency_skill() -> void:
	_grant("skill:worn", 0.0)
	TestSupport.down_player(self, _player, _ROOMY_CEILING)
	var controls := _touch_controls()
	assert_array(controls._downed_source_actions()).is_equal(["hp_max", "scar", "skill:worn"])

	_tap(controls.downed_source_button_center("skill:worn"))
	assert_bool(controls._downed_option_payable("struggle")).is_false()
	_tap(controls.button_center(DownedResolver.LET_GO))

	assert_int(_panel_frames.size()).is_equal(1)
	assert_str(str(_panel_frames[-1]["option"])).is_equal("let_go")
	assert_bool(_player.is_dead).is_true()
	assert_str(_player._pending_death_kept_skill_id).is_equal("skill:worn")


## The touch surface offers let go as its fifth button and forwards the payer
## row's skill as the one kept, through the same request the panel sends.
func test_the_touch_let_go_button_forwards_the_skill_on_the_payer_row() -> void:
	_grant("skill:tide", 30.0)
	TestSupport.down_player(self, _player, _ROOMY_CEILING)
	var controls := _touch_controls()
	assert_bool(controls.visible_button_actions().has(DownedResolver.LET_GO)).is_true()

	_tap(controls.downed_source_button_center("skill:tide"))
	_tap(controls.button_center(DownedResolver.LET_GO))

	assert_int(_panel_frames.size()).is_equal(1)
	assert_str(str(_panel_frames[-1]["option"])).is_equal("let_go")
	assert_bool(_player.is_dead).is_true()
	assert_str(_player._pending_death_kept_skill_id).is_equal("skill:tide")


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
