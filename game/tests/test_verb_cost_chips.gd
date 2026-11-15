extends GdUnitTestSuite

# RFC 0018 H4 (#1086): what a verb costs, read off the button. `VerbCostReadout` turns a verb
# into the pool it draws from, the amount the next press will charge, the mana an infused press
# adds and the turns left on its cooldown; `VerbCostChip` draws that on each battle-bar button and
# `TouchVerbCost` on each touch circle. The chips are in the body hue (a verb is paid from body),
# the mana chip in the mana hue, and the cooldown chip in tokens that are not a pool.
#
# The menu setup follows `test_mark_surfaces.gd`. No test here hits a model (D-LLM).

const _BODY_COSTS := {
	"strike": 15,
	"observe": 3,
	"dodge": 22,
	"jump": 12,
	"persuade": 18,
	"intimidate": 20,
	"deceive": 16,
	"soothe": 14,
}
const _BODY_CHIP := "BodyChip"
const _MANA_CHIP := "ManaChip"
const _COOLDOWN_CHIP := "CooldownChip"

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare
var _menu: BattleActionMenu
var _net: NetLoopback


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	var fight := TestSupport.make_combat_arena(_arena)
	_player = auto_free(fight["player"])
	_enemy = auto_free(fight["enemy"])
	MomentumSupport.toughen(_enemy)
	_arena.run_state.run_seed = 1
	_menu = TestSupport.make_battle_menu(_arena, _player)
	auto_free(_menu)
	add_child(_menu)


func after_test() -> void:
	if _net != null:
		_net.teardown()
		_net = null
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


# --- The readout --------------------------------------------------------------


func test_every_battle_bar_verb_reads_body_and_its_authored_cost() -> void:
	for verb: String in _BODY_COSTS:
		var entry := VerbCostReadout.read(_player, verb)
		assert_str(str(entry["pool"])).is_equal("body")
		assert_int(entry["amount"]).override_failure_message("%s's body cost" % verb).is_equal(
			_BODY_COSTS[verb]
		)
		assert_bool(entry["per_second"]).is_false()
		assert_int(entry["infusion_mana"]).is_equal(0)
		assert_int(entry["cooldown"]).is_equal(0)


func test_block_reads_its_drain_per_second_and_the_rest_of_the_non_verbs_read_nothing() -> void:
	var block := VerbCostReadout.read(_player, VerbParams.BLOCK)
	assert_int(block["amount"]).is_equal(6)
	assert_bool(block["per_second"]).is_true()
	for not_a_verb: String in ["", "answer_call_out", "social_menu", "infuse"]:
		assert_dict(VerbCostReadout.read(_player, not_a_verb)).is_empty()
	assert_dict(VerbCostReadout.read(null, VerbParams.STRIKE)).is_empty()


func test_make_chip_draws_the_shared_chip_in_the_given_colours() -> void:
	# RFC 0018 H3 (#1087): the skill row reuses the cost chip rather than redrawing one.
	var chip: PanelContainer = auto_free(
		VerbCostChip.make_chip("Probe", UITokens.BORDER, UITokens.INK_MUTED)
	)
	assert_str(chip.name).is_equal("Probe")
	assert_bool(chip.visible).is_false()
	var label := chip.get_child(0) as Label
	assert_object(label).is_not_null()
	assert_bool(label.get_theme_color("font_color").is_equal_approx(UITokens.INK_MUTED)).is_true()
	var ground := chip.get_theme_stylebox("panel") as StyleBoxFlat
	assert_bool(ground.border_color.is_equal_approx(UITokens.BORDER)).is_true()


func test_a_zero_cost_verb_has_no_chip_entries() -> void:
	var entry := VerbCostReadout.read(_player, VerbParams.CROUCH)
	assert_int(int(entry.get("amount", 0))).is_equal(0)
	assert_int(int(entry.get("infusion_mana", 0))).is_equal(0)
	assert_int(int(entry.get("cooldown", 0))).is_equal(0)


# --- Momentum -----------------------------------------------------------------


func test_a_strike_streak_discounts_the_amount_and_never_undershoots_the_charge() -> void:
	# Shown before strike 1..6: 15, then 13.5 up to 14, 12 (15 * 0.8 is 12.000000000000002, which
	# must not read 13), 10.5 up to 11, and the 0.4 cap at 9.
	var expected := [15, 14, 12, 11, 9, 9]
	for index in expected.size():
		var shown := VerbCostReadout.read(_player, VerbParams.STRIKE)
		(
			assert_int(shown["amount"])
			. override_failure_message("strike chip before strike %d" % (index + 1))
			. is_equal(expected[index])
		)
		var press := MomentumSupport.press(_player, VerbParams.STRIKE, {"target": _enemy})
		(
			assert_float(float(shown["amount"]))
			. override_failure_message("the chip must not undershoot the charge")
			. is_greater_equal(press["body_delta"] - 0.0001)
		)
		(
			assert_float(float(shown["amount"]))
			. override_failure_message("the chip must not overshoot the charge by a whole point")
			. is_less(press["body_delta"] + 1.0)
		)


## Float noise on a cost that is a whole number (15 times 0.8 can land a hair over 12) must not
## lift it to the next integer.
func test_a_cost_a_hair_over_a_whole_number_does_not_round_up() -> void:
	var spec := _player.verb_controller.verb_params.get_spec(VerbParams.DODGE)
	var authored := spec.cost
	spec.cost = 12.0005
	var shown := VerbCostReadout.read(_player, VerbParams.DODGE)
	spec.cost = authored
	assert_int(shown["amount"]).is_equal(12)


func test_a_held_stance_reads_its_undiscounted_rate_at_streak_two() -> void:
	for _press in 2:
		_player.cooldowns.clear()
		MomentumSupport.press(_player, VerbParams.BLOCK, {})
	assert_int(_player.verb_momentum_component.streak_for(VerbParams.BLOCK)).is_equal(2)
	var entry := VerbCostReadout.read(_player, VerbParams.BLOCK)
	var spec := _player.verb_controller.modified_spec(VerbParams.BLOCK)
	assert_int(entry["amount"]).is_equal(6)
	assert_bool(entry["per_second"]).is_true()
	assert_int(entry["amount"]).is_equal(ceili(spec.cost))
	# A chip run through the discount would show a rate nobody pays; the readout skips it.
	(
		assert_float(_player.verb_momentum_component.preview_cost(VerbParams.BLOCK, 6.0))
		. is_equal_approx(4.8, 0.0001)
	)


func test_sprint_reads_through_the_same_drained_branch() -> void:
	var spec := _player.verb_controller.modified_spec(VerbParams.SPRINT)
	var entry := VerbCostReadout.read(_player, VerbParams.SPRINT)
	if spec.cost <= 0.0:
		assert_int(int(entry.get("amount", 0))).is_equal(0)
		return
	assert_bool(entry["per_second"]).is_true()
	assert_int(entry["amount"]).is_equal(ceili(spec.cost))


# --- Mana ---------------------------------------------------------------------


func test_the_mana_amount_is_half_the_authored_cost_and_never_discounted() -> void:
	for verb: String in [VerbParams.STRIKE, SocialVerbs.PERSUADE]:
		var authored := _player.verb_controller.verb_params.get_spec(verb)
		var entry := VerbCostReadout.read(_player, verb, true)
		assert_int(entry["infusion_mana"]).is_equal(ceili(VerbPayment.infusion_mana(authored)))
	assert_int(VerbCostReadout.read(_player, VerbParams.STRIKE, true)["infusion_mana"]).is_equal(8)
	assert_int(VerbCostReadout.read(_player, SocialVerbs.PERSUADE, true)["infusion_mana"]).is_equal(
		9
	)
	for _press in 4:
		MomentumSupport.press(_player, VerbParams.STRIKE, {"target": _enemy})
	assert_int(VerbCostReadout.read(_player, VerbParams.STRIKE, true)["infusion_mana"]).is_equal(8)
	# Not infused, or not an infusable verb: no mana amount.
	assert_int(VerbCostReadout.read(_player, VerbParams.STRIKE)["infusion_mana"]).is_equal(0)
	assert_int(VerbCostReadout.read(_player, VerbParams.DODGE, true)["infusion_mana"]).is_equal(0)


## The chip and the "!" hint read one spec through one function, so they cannot disagree.
func test_the_mana_chip_agrees_with_the_short_on_mana_hint() -> void:
	var raw := VerbPayment.infusion_mana(_player.verb_controller.verb_params.get_spec("strike"))
	TestSupport.set_pools(_player, 150.0, raw - 0.5)
	assert_bool(InfusionRequest.short_on_mana(_player, "strike")).is_true()
	assert_float(float(VerbCostReadout.read(_player, "strike", true)["infusion_mana"])).is_greater(
		_player.mana_component.current
	)
	TestSupport.set_pools(_player, 150.0, raw)
	assert_bool(InfusionRequest.short_on_mana(_player, "strike")).is_false()
	(
		assert_float(float(VerbCostReadout.read(_player, "strike", true)["infusion_mana"]))
		. is_greater_equal(raw)
	)


# --- Cooldown -----------------------------------------------------------------


func test_a_cooldown_reads_its_remaining_turns_and_clears_as_they_pass() -> void:
	# Observe is a two-turn cooldown, and the turn it fires on is the first of them (D-COOLDOWN),
	# so one turn is left once the press has resolved.
	var pressed := MomentumSupport.press(_player, VerbParams.OBSERVE, {"target": _enemy})
	assert_str(str(pressed["event"]["outcome"])).is_equal("success")
	assert_int(_player.verb_controller.cooldown_remaining_turns(VerbParams.OBSERVE)).is_equal(1)
	assert_int(VerbCostReadout.read(_player, VerbParams.OBSERVE)["cooldown"]).is_equal(1)
	_player.cooldowns[VerbParams.OBSERVE] = _player.turn_count + 2
	assert_int(VerbCostReadout.read(_player, VerbParams.OBSERVE)["cooldown"]).is_equal(2)
	_player.turn_count += 1
	assert_int(VerbCostReadout.read(_player, VerbParams.OBSERVE)["cooldown"]).is_equal(1)
	_player.turn_count += 1
	assert_int(VerbCostReadout.read(_player, VerbParams.OBSERVE)["cooldown"]).is_equal(0)


## A guest holds neither the streak, the cooldown table nor the turn count (RFC 0018 H2 owes
## them), so it reads the base cost and no cooldown rather than a stale local value.
func test_a_replica_reads_the_base_cost_and_no_cooldown() -> void:
	_net = NetLoopback.new(get_tree())
	var guest := await _net.spawn_client_owned_player()
	assert_object(guest).is_not_null()
	assert_bool(ActorAttributes.is_replica(guest)).is_true()
	guest.cooldowns["observe"] = guest.turn_count + 2
	guest.verb_momentum_component._last_verb = VerbParams.STRIKE
	guest.verb_momentum_component._run = 3
	assert_int(guest.verb_momentum_component.streak_for(VerbParams.STRIKE)).is_equal(3)
	var strike := VerbCostReadout.read(guest, VerbParams.STRIKE)
	assert_int(strike["amount"]).is_equal(15)
	assert_int(VerbCostReadout.read(guest, VerbParams.OBSERVE)["cooldown"]).is_equal(0)


# --- Chip colours -------------------------------------------------------------


func test_chip_colours_are_the_pool_hues_and_three_tokens_on_the_deep_ground() -> void:
	_player.cooldowns[VerbParams.OBSERVE] = _player.turn_count + 2
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])
	_show()
	var allowed: Array[Color] = [
		UITokens.POOL_HP,
		UITokens.POOL_WILL,
		UITokens.POOL_MANA,
		UITokens.POOL_BODY,
		UITokens.GROUND_DEEP,
		UITokens.BORDER,
		UITokens.INK_MUTED,
	]
	var body := _chip(_menu._buttons["strike"], _BODY_CHIP)
	_assert_chip_colours(body, PoolReadout.hue(&"body"), PoolReadout.hue(&"body"))
	var mana := _chip(_menu._buttons["strike+heat"], _MANA_CHIP)
	_assert_chip_colours(mana, PoolReadout.hue(&"mana"), PoolReadout.hue(&"mana"))
	var cooldown := _chip(_menu._buttons["observe"], _COOLDOWN_CHIP)
	assert_bool(cooldown.visible).is_true()
	_assert_chip_colours(cooldown, UITokens.BORDER, UITokens.INK_MUTED)

	var chips := 0
	for button: Button in _menu._buttons.values():
		var holder := button.get_node_or_null(VerbCostChip.NODE_NAME)
		if holder == null:
			continue
		for chip: PanelContainer in holder.get_children():
			chips += 1
			var box := chip.get_theme_stylebox("panel") as StyleBoxFlat
			TestSupport.assert_color(
				self, box.bg_color, UITokens.GROUND_DEEP, "every ground is deep"
			)
			for color: Color in [box.bg_color, box.border_color, _text_color(chip)]:
				(
					assert_bool(_in_set(color, allowed))
					. override_failure_message(
						"%s draws a colour outside the pool hues and tokens" % chip.name
					)
					. is_true()
				)
	assert_int(chips).is_greater(0)


func test_each_pool_hue_reads_on_the_deep_ground() -> void:
	for id: StringName in PoolReadout.POOLS:
		(
			assert_float(_contrast(PoolReadout.hue(id), UITokens.GROUND_DEEP))
			. override_failure_message("%s on the chip ground" % id)
			. is_greater_equal(UITokens.MIN_POOL_CONTRAST)
		)
	assert_float(_contrast(UITokens.INK_MUTED, UITokens.GROUND_DEEP)).is_greater_equal(
		UITokens.MIN_POOL_CONTRAST
	)


# --- The battle bar -----------------------------------------------------------


func test_each_verb_button_carries_exactly_one_chip_holder_with_a_body_chip() -> void:
	_show()
	_menu._toggle_social()
	_menu.refresh()
	for verb: String in BattleActionMenu.MAIN_ACTIONS + BattleActionMenu.SOCIAL_ACTIONS:
		var button := _menu._buttons[verb] as Button
		assert_int(_holders_of(button).size()).is_equal(1)
		var chip := _chip(button, _BODY_CHIP)
		assert_bool(chip.visible).is_true()
		var expected := str(VerbCostReadout.read(_player, verb)["amount"])
		if verb == VerbParams.BLOCK:
			expected += "/s"
		assert_str(_chip_text(chip)).is_equal(expected)
	for bare: String in [BattleActionMenu.ANSWER_ACTION]:
		assert_int(_holders_of(_menu._buttons[bare] as Button).size()).is_equal(0)
	for row: Node in [_menu._main_row, _menu._social_row]:
		for button: Button in row.get_children():
			if button.text.begins_with("Talk") or button.text == "Back":
				assert_int(_holders_of(button).size()).is_equal(0)


func test_a_cooling_verb_shows_a_turns_chip_and_a_ready_verb_does_not() -> void:
	_player.cooldowns[VerbParams.OBSERVE] = _player.turn_count + 2
	_show()
	var observe := _menu._buttons["observe"] as Button
	assert_bool(_chip(observe, _COOLDOWN_CHIP).visible).is_true()
	assert_str(_chip_text(_chip(observe, _COOLDOWN_CHIP))).is_equal("2 turns")
	assert_bool(_chip(_menu._buttons["dodge"], _COOLDOWN_CHIP).visible).is_false()
	_player.turn_count += 1
	_show()
	assert_str(_chip_text(_chip(observe, _COOLDOWN_CHIP))).is_equal("1 turn")
	_player.turn_count += 1
	_show()
	assert_bool(_chip(observe, _COOLDOWN_CHIP).visible).is_false()


func test_a_streak_changes_the_strike_chip_on_the_next_refresh() -> void:
	_show()
	assert_str(_chip_text(_chip(_menu._buttons["strike"], _BODY_CHIP))).is_equal("15")
	_player.verb_momentum_component._last_verb = VerbParams.STRIKE
	_player.verb_momentum_component._run = 1
	_show()
	assert_str(_chip_text(_chip(_menu._buttons["strike"], _BODY_CHIP))).is_equal("14")


func test_infused_buttons_show_a_body_chip_and_a_mana_chip_and_no_cooldown_chip() -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])
	_player.cooldowns[VerbParams.OBSERVE] = _player.turn_count + 2
	_show()
	var strike := _menu._buttons["strike+heat"] as Button
	assert_str(_chip_text(_chip(strike, _BODY_CHIP))).is_equal("15")
	assert_str(_chip_text(_chip(strike, _MANA_CHIP))).is_equal("8")
	assert_bool(strike.has_node("%s/%s" % [VerbCostChip.NODE_NAME, _COOLDOWN_CHIP])).is_false()
	_menu._toggle_social()
	_show()
	for verb: String in BattleActionMenu.SOCIAL_ACTIONS:
		var button := _menu._buttons["%s+heat" % verb] as Button
		var authored := _player.verb_controller.verb_params.get_spec(verb)
		assert_str(_chip_text(_chip(button, _BODY_CHIP))).is_equal(str(ceili(authored.cost)))
		assert_str(_chip_text(_chip(button, _MANA_CHIP))).is_equal(
			str(ceili(VerbPayment.infusion_mana(authored)))
		)
		assert_bool(button.has_node("%s/%s" % [VerbCostChip.NODE_NAME, _COOLDOWN_CHIP])).is_false()


func test_a_rebuilt_infused_row_releases_its_chips() -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])
	_show()
	var strike := _menu._buttons["strike+heat"] as Button
	assert_int(_holders_of(strike).size()).is_equal(1)
	_menu._toggle_social()
	_show()
	assert_bool(is_instance_valid(strike) and strike.is_inside_tree()).is_false()
	assert_bool(_menu._buttons.has("strike+heat")).is_false()


func test_attach_is_refused_without_a_word_a_tree_a_verb_or_when_already_attached() -> void:
	var worded: Button = auto_free(Button.new())
	worded.text = "Strike"
	assert_object(VerbCostChip.attach(worded, VerbParams.STRIKE)).is_null()
	add_child(worded)
	assert_object(VerbCostChip.attach(worded, "talk")).is_null()
	assert_object(VerbCostChip.attach(worded, "")).is_null()
	assert_object(VerbCostChip.attach(worded, VerbParams.STRIKE)).is_not_null()
	assert_object(VerbCostChip.attach(worded, VerbParams.STRIKE)).is_null()
	assert_int(_holders_of(worded).size()).is_equal(1)
	VerbCostChip.release(worded)
	assert_int(_holders_of(worded).size()).is_equal(0)
	var bare: Button = auto_free(Button.new())
	add_child(bare)
	assert_object(VerbCostChip.attach(bare, VerbParams.STRIKE)).is_null()


# --- Layout (R3d) -------------------------------------------------------------


func test_the_main_row_and_the_social_row_fit_their_line_with_chips() -> void:
	var line := BattleActionMenu.PANEL_SIZE.x - 36.0
	_show()
	for verb: String in BattleActionMenu.MAIN_ACTIONS:
		var button := _menu._buttons[verb] as Button
		var expected := maxf(
			BattleActionMenu.BUTTON_WIDTH_PX,
			_plain_min_x(button.text) + VerbMarkButton.RESERVE_PX + VerbCostChip.RESERVE_PX
		)
		assert_float(button.get_combined_minimum_size().x).is_equal_approx(expected, 0.01)
	(_menu._buttons[BattleActionMenu.ANSWER_ACTION] as Button).visible = true
	assert_float(_menu._main_row.get_combined_minimum_size().x).is_less_equal(line)
	_menu._toggle_social()
	_show()
	assert_float(_menu._social_row.get_combined_minimum_size().x).is_less_equal(line)


func test_infused_rows_fit_four_to_the_line_with_chips_and_the_hint() -> void:
	TestSupport.set_pools(_player, 150.0, 0.0)
	for damage_type: String in ["heat", "chill", "shock"]:
		TestSupport.grant_to(
			_player,
			[TestSupport.make_shape_effect({"damage_type": damage_type})],
			"skill:%s" % damage_type
		)
	_show()
	_menu._toggle_social()
	_show()
	for key: String in _menu._buttons.keys():
		if not "+" in key:
			continue
		var button := _menu._buttons[key] as Button
		assert_str(button.text).ends_with(BattleInfusionButtons.HINT_MARK)
		assert_float(button.get_combined_minimum_size().x).is_less_equal(
			BattleInfusionButtons.BUTTON_WIDTH_PX
		)
	# The infused region keeps its own line however wide the panel is.
	var flow := _menu._panel.find_child("InfusedActions", true, false) as Control
	assert_float(flow.size.x).is_equal(BattleInfusionButtons.LINE_WIDTH_PX)
	var per_line := BattleInfusionButtons.PER_LINE
	var gap := 8.0
	(
		assert_float(per_line * BattleInfusionButtons.BUTTON_WIDTH_PX + (per_line - 1) * gap)
		. is_less_equal(BattleInfusionButtons.LINE_WIDTH_PX)
	)
	(
		assert_float((per_line + 1) * BattleInfusionButtons.BUTTON_WIDTH_PX + per_line * gap)
		. is_greater(BattleInfusionButtons.LINE_WIDTH_PX)
	)


# --- Touch --------------------------------------------------------------------


func test_touch_entries_match_the_readout_and_add_the_armed_types_mana() -> void:
	for verb: String in _BODY_COSTS:
		var plain := TouchVerbCost.entries(_player, verb, true, "")
		assert_dict(plain).is_equal(VerbCostReadout.read(_player, verb))
	var armed := TouchVerbCost.entries(_player, VerbParams.STRIKE, true, "heat")
	assert_int(armed["infusion_mana"]).is_equal(8)
	assert_int(armed["amount"]).is_equal(15)
	# An armed type does not reach a verb it cannot infuse.
	(
		assert_int(TouchVerbCost.entries(_player, VerbParams.DODGE, true, "heat")["infusion_mana"])
		. is_equal(0)
	)


func test_touch_draws_nothing_out_of_combat_or_for_a_non_verb() -> void:
	assert_dict(TouchVerbCost.entries(_player, VerbParams.STRIKE, false, "")).is_empty()
	for action: String in ["social_menu", TouchInfusion.ACTION, "hold", "answer_call_out"]:
		assert_dict(TouchVerbCost.entries(_player, action, true, "")).is_empty()
	for action: String in DownedResolver.OPTIONS:
		assert_dict(TouchVerbCost.entries(_player, action, true, "")).is_empty()


func test_every_costed_touch_verb_has_an_entry_in_combat() -> void:
	var actions: Array = []
	actions.append_array(TouchControls.COMBAT_BUTTON_ACTIONS)
	actions.append_array(TouchControls.SOCIAL_ACTIONS)
	var costed := 0
	for action: String in actions:
		if not action in VerbParams.VERB_IDS:
			continue
		if _player.verb_controller.modified_spec(action).cost <= 0.0:
			continue
		costed += 1
		(
			assert_bool(TouchVerbCost.entries(_player, action, true, "").is_empty())
			. override_failure_message("%s has a cost and no touch chip" % action)
			. is_false()
		)
	assert_int(costed).is_greater_equal(9)


# --- Helpers ------------------------------------------------------------------


## The bar only draws in a fight, and a fight lets the enemy's turns reset a streak, so the readout
## cases above run without one and the bar cases begin it here.
func _show() -> void:
	if not _arena.turn_controller.is_combat_for(_player):
		_arena.turn_controller.enabled = true
		_arena.turn_controller.begin_battle(_player)
	_menu._process(0.0)


func _holders_of(button: Button) -> Array[Node]:
	var found: Array[Node] = []
	for child: Node in button.get_children():
		if child.name == VerbCostChip.NODE_NAME:
			found.append(child)
	return found


func _chip(button: Button, chip_name: String) -> PanelContainer:
	return button.get_node("%s/%s" % [VerbCostChip.NODE_NAME, chip_name]) as PanelContainer


func _label_of(chip: PanelContainer) -> Label:
	return chip.get_child(0) as Label


func _chip_text(chip: PanelContainer) -> String:
	return _label_of(chip).text


func _text_color(chip: PanelContainer) -> Color:
	return _label_of(chip).get_theme_color("font_color")


func _assert_chip_colours(chip: PanelContainer, border: Color, text: Color) -> void:
	var box := chip.get_theme_stylebox("panel") as StyleBoxFlat
	TestSupport.assert_color(self, box.bg_color, UITokens.GROUND_DEEP, "%s ground" % chip.name)
	TestSupport.assert_color(self, box.border_color, border, "%s border" % chip.name)
	TestSupport.assert_color(self, _text_color(chip), text, "%s text" % chip.name)


func _in_set(color: Color, allowed: Array[Color]) -> bool:
	for candidate: Color in allowed:
		if color.is_equal_approx(candidate):
			return true
	return false


func _plain_min_x(text: String) -> float:
	var plain: Button = auto_free(Button.new())
	plain.text = text
	add_child(plain)
	return plain.get_combined_minimum_size().x


## WCAG 2.x contrast ratio of two opaque colours, as `test_ui_tokens.gd` computes it.
func _contrast(a: Color, b: Color) -> float:
	var la := _luminance(a)
	var lb := _luminance(b)
	return (maxf(la, lb) + 0.05) / (minf(la, lb) + 0.05)


func _luminance(color: Color) -> float:
	var channels: Array[float] = []
	for channel: float in [color.r, color.g, color.b]:
		channels.append(
			channel / 12.92 if channel <= 0.04045 else pow((channel + 0.055) / 1.055, 2.4)
		)
	return 0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2]
