extends GdUnitTestSuite

## How the level-up menu draws what it was given (#142): the oracle's candidates
## as buttons whose text is a second reading of the Effect grammar, the canned
## upgrades' fixed 44 px row, and a panel that grows to fit a long effects line
## and is shrunk to fit a short viewport. An oracle card shows the skill's name
## and what its effects do, never its flavor (#771).
##
## Oracle traffic goes through `LinkSupport.StubPeer`: no test here opens a real
## socket or reaches a model (D-LLM).

var _arena: Arena
var _peer: LinkSupport.StubPeer


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(12345)


func after_test() -> void:
	# Mode changes detach `LevelUpScreen` panels with `queue_free`; flush them so
	# the run reports no orphans (see `test_level_up_offers.gd`).
	await get_tree().process_frame
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_offer_present_at_level_up_shows_candidates() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:candidates")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var simple := TestSupport.make_skill({"id": "skill:simple", "name": "Tide Step"})
	var chained := (
		TestSupport
		. make_skill(
			{
				"id": "skill:chained",
				"name": "Undertow",
				"effects": [{"form": "chain", "from": "dodge", "to": "strike", "window_turns": 1}],
			}
		)
	)

	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id, "candidates": [simple, chained]})

	(
		assert_bool(OracleLink._offer_actors.has(offer_id))
		. override_failure_message(
			"presentation must release the wire correlation, not hold it until the pick"
		)
		. is_false()
	)

	var screen := _screen(player)
	assert_array(screen._buttons.keys()).contains(["skill:simple", "skill:chained"])
	# The expected phrasings are stated here rather than read back out of
	# `EffectsSummary`, so this suite is a second reading of the Effect grammar
	# instead of an echo of the renderer.
	assert_str(_button_text(screen, "skill:simple")).contains("Tide Step")
	assert_str(_button_text(screen, "skill:simple")).contains("Increases dodge cooldown by 1 turn")
	assert_str(_button_text(screen, "skill:chained")).contains("Undertow")
	assert_str(_button_text(screen, "skill:chained")).contains(
		"Dodge chains into strike within 1 turn"
	)


## #660: a `last_verbs` condition used to reach the button as a raw list dump
## (`[["strike", "strike", "strike"]]`). The button reads a sequence instead,
## on the card's second line.
func test_oracle_button_for_a_bare_last_verbs_leaf_shows_a_sequence() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:sequence")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var skill := TestSupport.make_skill({"id": "skill:sequence", "effects": [_sequence_effect()]})

	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id, "candidates": [skill]})

	var text := _button_text(_screen(player), "skill:sequence")
	assert_str(text).contains("strike then strike then strike")
	assert_str(text).not_contains("[[")
	assert_str(text).not_contains('"')
	assert_str(text).not_contains("{")
	assert_str(text).not_contains("<null>")
	(
		assert_int(text.count("["))
		. override_failure_message("the card has no wrapper bracket: %s" % text)
		. is_equal(0)
	)
	assert_int(text.split("\n").size()).is_equal(2)


## #751: a shape-only candidate used to reach the button as `Name — flavor  []`,
## because a shape has no `target` and its clause came out empty. The card is
## now `Name\n<effects>`, so the shape's line is its second line.
func test_oracle_button_for_a_shape_only_offer_shows_an_effect_line() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:shape")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var shape := ContractFixtures.load_doc(
		self, "%s/fixtures/effect/valid/15_shape_shock.json" % ContractLoader.contract_dir()
	)
	shape.erase("_note")
	var skill := TestSupport.make_skill(
		{"id": "skill:shape", "name": "Undertow", "effects": [shape]}
	)

	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id, "candidates": [skill]})

	var text := _button_text(_screen(player), "skill:shape")
	assert_str(text).contains("Persuade marks the tiles around it with shock")
	assert_str(text).not_contains("[]")
	(
		assert_int(text.count("["))
		. override_failure_message("the card has no wrapper bracket: %s" % text)
		. is_equal(0)
	)
	assert_int(text.count("]")).is_equal(0)
	assert_int(text.split("\n").size()).is_equal(2)


func test_oracle_buttons_grow_to_fit_a_long_effects_line() -> void:
	LinkSupport.connect_oracle_link()
	var screen := _open_menu_at("player:long-effects", Vector2(1152.0, 648.0))

	_deliver_three_candidates(screen)

	# Distinct ids are the point: `_buttons` is keyed by id, so a shared id would
	# collapse the trio into one button and the assertions below would test one.
	assert_int(screen._buttons.size()).is_equal(3)
	var short := screen._buttons["skill:short"] as Button
	var long_a := screen._buttons["skill:long_a"] as Button
	var long_b := screen._buttons["skill:long_b"] as Button
	# The short candidate is a name line plus one effects line: two lines, 58 px.
	assert_float(short.size.y).is_equal(LevelUpScreen.choice_height(short.text))
	assert_float(short.size.y).is_equal(58.0)
	assert_float(long_a.size.y).is_greater(short.size.y)
	assert_float(long_b.size.y).is_greater(short.size.y)

	assert_float(long_a.position.y).is_greater_equal(short.position.y + short.size.y)
	assert_float(long_b.position.y).is_greater_equal(long_a.position.y + long_a.size.y)

	var panel := screen.get_node("Panel") as ColorRect
	var hint := screen.get_node("Panel/Hint") as Label
	var lowest_bottom := long_b.position.y + long_b.size.y
	assert_float(panel.size.y).is_greater(LevelUpScreen.PANEL_SIZE.y)
	assert_float(lowest_bottom).is_less_equal(panel.size.y)
	assert_float(hint.position.y).is_greater_equal(lowest_bottom)
	assert_float(hint.position.y + hint.size.y).is_less_equal(panel.size.y)
	assert_float(panel.position.y).is_greater_equal(0.0)
	assert_float(panel.position.y + panel.size.y * panel.scale.y).is_less_equal(
		screen.size.y + 0.001
	)


func test_grown_oracle_panel_is_shrunk_to_a_short_viewport() -> void:
	LinkSupport.connect_oracle_link()
	var screen := _open_menu_at("player:short-window", Vector2(1152.0, 400.0))

	_deliver_three_candidates(screen)

	var panel := screen.get_node("Panel") as ColorRect
	var hint := screen.get_node("Panel/Hint") as Label
	assert_float(panel.size.y).is_greater(LevelUpScreen.PANEL_SIZE.y)
	var expected := LevelUpScreen.fit_scale(
		screen.size, panel.size, UIScale.factor_for_viewport(screen.size)
	)
	assert_float(panel.scale.x).is_less(1.0)
	assert_float(panel.scale.x).is_equal_approx(expected, 0.001)
	assert_float(panel.scale.x).is_equal_approx(400.0 / panel.size.y, 0.001)
	assert_float(panel.size.y * panel.scale.y).is_less_equal(screen.size.y + 0.001)
	assert_float(panel.position.y).is_greater_equal(-0.001)
	var hint_bottom := panel.position.y + (hint.position.y + hint.size.y) * panel.scale.y
	assert_float(hint_bottom).is_less_equal(screen.size.y + 0.001)


## #771: an oracle card is the skill's name, then on a second line what its
## effects do. The flavor stays in the skill document, not on the card.
func test_oracle_card_shows_the_name_then_the_effects_and_no_flavor() -> void:
	var screen := _deliver_one(
		{"id": "skill:plain", "name": "Tide Step", "flavor": "zz-flavor-sentinel"}
	)

	var text := _button_text(screen, "skill:plain")
	var lines := text.split("\n")
	assert_int(lines.size()).is_equal(2)
	assert_str(lines[0]).is_equal("Tide Step")
	assert_str(lines[1]).is_equal("Increases dodge cooldown by 1 turn")
	assert_str(text).not_contains("zz-flavor-sentinel")
	assert_str(text).not_contains("—")


func test_oracle_card_adds_a_positive_mana_cost_and_omits_zero() -> void:
	var costed := _deliver_one({"id": "skill:costed", "costs": {"mana": 12}}, "player:mana-12")
	var free := _deliver_one({"id": "skill:free", "costs": {}}, "player:mana-none")
	var zero := _deliver_one({"id": "skill:zero", "costs": {"mana": 0}}, "player:mana-zero")

	var costed_lines := _button_text(costed, "skill:costed").split("\n")
	assert_str(costed_lines[1]).ends_with("  •  12 mana")
	assert_str(costed_lines[1]).is_equal("Increases dodge cooldown by 1 turn  •  12 mana")
	assert_str(_button_text(free, "skill:free")).not_contains("mana")
	assert_str(_button_text(zero, "skill:zero")).not_contains("mana")


## An effect with an empty `target`, and an empty `effects` array, are both
## rejected by `validate_skill`, so neither can arrive over the offer link. The
## override path is the way to put such a candidate on the card.
func test_oracle_card_with_no_readable_effects_is_the_name_alone() -> void:
	var player := TestSupport.add_player_to_arena(self, _arena, "player:blank")
	var screen := _screen(player)
	var blank := (
		TestSupport
		. make_skill(
			{
				"id": "skill:blank",
				"name": "Blank Slate",
				"effects":
				[{"target": "", "op": "add", "value": 1, "duration": "instant", "when": null}],
			}
		)
	)

	screen.open(player, [blank], LevelUpScreen.Mode.ORACLE, "offer:blank")

	assert_str(screen._choice_text(blank, "skill:blank")).is_equal("Blank Slate")
	var button := screen._buttons["skill:blank"] as Button
	assert_str(button.text).is_equal("Blank Slate")
	assert_float(button.size.y).is_equal(44.0)
	assert_str(EffectsSummary.summarize_skill(blank)).is_empty()


## Two-line cards are 58 px, so two of them fit the base panel exactly and three
## grow it by a few pixels rather than by a whole line.
func test_effects_only_cards_keep_the_panel_near_its_base_size() -> void:
	LinkSupport.connect_oracle_link()
	var two := _open_menu_at("player:two-cards", Vector2(1152.0, 648.0))
	(
		LinkSupport
		. deliver_offer(
			_peer,
			{
				"offer_id": TestSupport.live_offer_id(_arena.run_level_up, two.player.actor_id),
				"candidates":
				[
					TestSupport.make_skill({"id": "skill:a"}),
					TestSupport.make_skill({"id": "skill:b"})
				],
			}
		)
	)

	var two_panel := two.get_node("Panel") as ColorRect
	assert_int(two._buttons.size()).is_equal(2)
	assert_vector(two_panel.size).is_equal(LevelUpScreen.PANEL_SIZE)

	var three := _open_menu_at("player:three-cards", Vector2(1152.0, 648.0))
	(
		LinkSupport
		. deliver_offer(
			_peer,
			{
				"offer_id": TestSupport.live_offer_id(_arena.run_level_up, three.player.actor_id),
				"candidates":
				[
					TestSupport.make_skill({"id": "skill:a"}),
					TestSupport.make_skill({"id": "skill:b"}),
					TestSupport.make_skill({"id": "skill:c"}),
				],
			}
		)
	)

	var three_panel := three.get_node("Panel") as ColorRect
	assert_int(three._buttons.size()).is_equal(3)
	assert_float(three_panel.size.y).is_greater_equal(LevelUpScreen.PANEL_SIZE.y)
	assert_float(three_panel.size.y).is_less(
		LevelUpScreen.PANEL_SIZE.y + LevelUpScreen.CHOICE_LINE_HEIGHT
	)


func test_canned_buttons_keep_the_fixed_44px_row() -> void:
	var screen := _open_menu_at("player:canned-row", Vector2(1152.0, 648.0))

	var panel := screen.get_node("Panel") as ColorRect
	var hint := screen.get_node("Panel/Hint") as Label
	assert_array(screen._buttons.keys()).contains(TestSupport.canned_ids(_arena))
	var previous: Button = null
	for button: Button in screen._buttons.values():
		assert_float(button.size.y).is_equal(44.0)
		if previous != null:
			assert_float(button.position.y - previous.position.y).is_equal(50.0)
		previous = button
	assert_vector(panel.size).is_equal(LevelUpScreen.PANEL_SIZE)
	assert_float(hint.position.y).is_equal(LevelUpScreen.PANEL_SIZE.y - 34.0)
	assert_vector(panel.scale).is_equal(Vector2.ONE * UIScale.factor_for_viewport(screen.size))


## R7: only a panel that actually grew is clamped to the viewport height. The
## canned panel keeps the width-only scale it always had, even where that
## overflows a window shorter than the panel; that is outside this ticket.
func test_canned_panel_is_not_shrunk_on_a_short_viewport() -> void:
	_assert_unclamped_panel(_open_menu_at("player:canned-short", Vector2(1152.0, 300.0)))


func test_listening_panel_is_not_shrunk_on_a_short_viewport() -> void:
	LinkSupport.connect_oracle_link()
	var screen := _open_menu_at("player:listening-short", Vector2(1152.0, 300.0))
	assert_int(screen._mode).is_equal(LevelUpScreen.Mode.LISTENING)

	_assert_unclamped_panel(screen)


## 72 chars a line, 22 px a line plus 14 px of padding, never below the 44 px
## canned row. An estimate on purpose: headless TextServer is not a measurement.
func test_choice_height_estimate_counts_wrapped_and_explicit_lines() -> void:
	assert_float(LevelUpScreen.choice_height("")).is_equal(44.0)
	assert_float(LevelUpScreen.choice_height("a".repeat(72))).is_equal(44.0)
	assert_float(LevelUpScreen.choice_height("a".repeat(73))).is_equal(58.0)
	assert_float(LevelUpScreen.choice_height("a\nb")).is_equal(58.0)
	assert_float(LevelUpScreen.choice_height("a".repeat(72) + "\n" + "b")).is_equal(58.0)
	assert_float(LevelUpScreen.choice_height("a".repeat(432))).is_equal(146.0)


func test_fit_scale_leaves_a_panel_that_fits_alone() -> void:
	var panel := Vector2(760.0, 350.0)
	assert_float(LevelUpScreen.fit_scale(Vector2(1152.0, 648.0), panel, 1.0)).is_equal(1.0)
	assert_float(LevelUpScreen.fit_scale(Vector2(2640.0, 1080.0), panel, 2.0)).is_equal(2.0)


func test_fit_scale_shrinks_a_grown_panel_to_the_viewport_height() -> void:
	var panel := Vector2(760.0, 620.0)
	var cases: Array = [[Vector2(1152.0, 400.0), 1.0], [Vector2(2640.0, 1080.0), 2.0]]
	for case: Array in cases:
		var viewport: Vector2 = case[0]
		var result := LevelUpScreen.fit_scale(viewport, panel, float(case[1]))
		assert_float(result).is_equal_approx(viewport.y / panel.y, 0.0001)
		assert_float(panel.y * result).is_less_equal(viewport.y + 0.001)
		var top := UIScale.centered_panel_position(viewport, panel, result)
		assert_float(top.y).is_greater_equal(-0.001)


func test_fit_scale_ignores_an_unmeasured_viewport() -> void:
	var panel := Vector2(760.0, 620.0)
	assert_float(LevelUpScreen.fit_scale(Vector2.ZERO, panel, 1.0)).is_equal(1.0)
	assert_float(LevelUpScreen.fit_scale(Vector2(1152.0, 648.0), Vector2.ZERO, 1.5)).is_equal(1.5)


func _screen(player: PlayerActor) -> LevelUpScreen:
	return player._level_up_screen()


## Opens the level-up menu for a fresh player, then pins the layout to a known
## viewport size (see `_fit_screen`).
func _open_menu_at(actor_id: String, viewport_size: Vector2) -> LevelUpScreen:
	var player := TestSupport.add_player_to_arena(self, _arena, actor_id)
	TestSupport.open_level_up_on_link(self, _arena, player)
	var screen := _screen(player)
	_fit_screen(screen, viewport_size)
	return screen


## Pins the layout to a known viewport. `_fit_viewport()` cannot do it: it
## re-reads the real viewport, which is 64x64 headless. The width factor is
## cached in `_ui_scale`, so the size alone would leave a stale factor.
func _fit_screen(screen: LevelUpScreen, viewport_size: Vector2) -> void:
	screen.size = viewport_size
	screen._ui_scale = UIScale.factor_for_viewport(viewport_size)
	screen._rebuild()


func _sequence_effect() -> Dictionary:
	return {
		"target": "verb.dodge.cooldown_turns",
		"op": "add",
		"value": 1,
		"when": {"field": "last_verbs", "op": "in", "value": [["strike", "strike", "strike"]]},
		"duration": "instant",
	}


## One short candidate and two with a long effects line. The ids are distinct
## because `_buttons` is keyed by id and `make_skill` defaults every id to the
## same one.
func _deliver_three_candidates(screen: LevelUpScreen) -> void:
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, screen.player.actor_id)
	var short := TestSupport.make_skill({"id": "skill:short", "flavor": "Roll with it."})
	var candidates := [
		short, _long_skill("skill:long_a", "Undertow"), _long_skill("skill:long_b", "Riptide")
	]
	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id, "candidates": candidates})


## A candidate whose effects line is about 208 characters: it wraps to three
## lines under its name.
func _long_skill(id: String, skill_name: String) -> Dictionary:
	return (
		TestSupport
		. make_skill(
			{
				"id": id,
				"name": skill_name,
				"effects": [_sequence_effect(), _sequence_effect(), _sequence_effect()],
			}
		)
	)


## Delivers one oracle candidate to a fresh player's menu and returns the screen.
## A test that needs several screens passes a distinct `actor_id` for each.
func _deliver_one(skill_overrides: Dictionary, actor_id := "player:one") -> LevelUpScreen:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, actor_id)
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var skill := TestSupport.make_skill(skill_overrides)
	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id, "candidates": [skill]})
	return _screen(player)


func _assert_unclamped_panel(screen: LevelUpScreen) -> void:
	var panel := screen.get_node("Panel") as ColorRect
	var factor := UIScale.factor_for_viewport(screen.size)
	assert_vector(panel.size).is_equal(LevelUpScreen.PANEL_SIZE)
	assert_vector(panel.scale).is_equal(Vector2.ONE * factor)
	assert_vector(panel.position).is_equal(
		UIScale.centered_panel_position(screen.size, LevelUpScreen.PANEL_SIZE, factor)
	)


func _button_text(screen: LevelUpScreen, choice_id: String) -> String:
	return (screen._buttons[choice_id] as Button).text
