extends GdUnitTestSuite

# RFC 0018 B2: where a skill's sigil is shown, and in what order the skill's fields read. The build
# row and the level-up card both read `SkillReadout.listing` in `SkillReadout.LISTING_ORDER`: sigil,
# name, mana cost, then the mana-free effect line. A sigil never shows without its name (D-TRUTH).
#
# The menu setup follows `test_level_up_panel.gd`; the build row setup follows
# `test_build_screen_skills.gd`. Fixtures only, no model, no network (D-LLM).

const ACTOR := "player:sigil"
# Contract fixture 172's evolve and fuse candidates, and the parents they name in the ledger.
const OFFER_FIXTURE := "172_offer_with_evolve_and_fuse_upgrades.json"
const HELD_LOOK := "skill:held-look"
const TIDE := "skill:tide-step"
const ANSWER := "skill:answering-cut"
const HELD_GAZE := "skill:held-gaze"

var _peer: LinkSupport.StubPeer
var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	SkillLedger.clear()
	EventSink.clear()
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(12345)
	_player = auto_free(TestSupport.make_player(ACTOR))
	_arena.actors.add_child(_player, true)


func after_test() -> void:
	SkillLedger.clear()
	EventSink.clear()
	TestSupport.reset_oracle_link()
	OracleLink.peer_factory = OracleLink.default_peer_factory()
	await get_tree().process_frame
	TestSupport.assert_input_flag_clear(self)


func test_the_listing_order_is_sigil_name_cost_effects() -> void:
	assert_array(SkillReadout.LISTING_ORDER).is_equal(["sigil", "name", "cost", "effects"])
	var listed := SkillReadout.listing(TestSupport.make_skill({"name": "Tide Step"}))
	assert_array(listed.keys()).contains_exactly(SkillReadout.LISTING_ORDER)


func test_build_row_order_is_sigil_name_cost_proficiency_then_mana_free_effects() -> void:
	var skill := TestSupport.make_skill({"id": "skill:free", "name": "Free Step"})
	SkillLedger.apply_grant(ACTOR, skill)
	var costed := TestSupport.make_skill(
		{"id": "skill:costed", "name": "Burst", "trigger": "dodge_then_strike"}
	)
	costed["costs"] = {"mana": 12}
	SkillLedger.apply_grant(ACTOR, costed)

	var screen := await LedgerSupport.open_build_screen(self, _player)
	var rows := screen.skill_rows()
	assert_int(rows.size()).is_equal(2)

	var head := rows[1].get_node("Head") as HBoxContainer
	var order: Array[String] = []
	for child: Node in head.get_children():
		order.append(child.name)
	assert_array(order).is_equal(["Sigil", "Name", "Cost", "Proficiency"])
	assert_str(LedgerSupport.row_text(rows[1], "Head/Cost")).is_equal("12 mana")
	assert_str(LedgerSupport.row_text(rows[0], "Head/Cost")).is_empty()

	var sigil := head.get_node("Sigil") as SigilView
	assert_dict(sigil.sigil).is_equal(SkillSigil.compose(costed))
	assert_str(LedgerSupport.row_text(rows[1], "Effects")).not_contains("mana")
	assert_str(LedgerSupport.row_text(rows[1], "Head/Name")).is_equal("Burst")
	screen.queue_free()


func test_rows_for_keys_are_additive() -> void:
	SkillLedger.apply_grant(ACTOR, TestSupport.make_skill({"id": "skill:a", "name": "A"}))
	var row := SkillReadout.rows_for(ACTOR)[0]
	assert_str(str(row["name"])).is_equal("A")
	assert_str(str(row["percent_text"])).is_equal("0%")
	assert_str(str(row["effects_text"])).is_not_empty()
	assert_dict(row["sigil"]).is_equal(
		SkillSigil.compose(TestSupport.make_skill({"id": "skill:a", "name": "A"}))
	)
	assert_str(str(row["cost"])).is_empty()


func test_menu_card_order_is_name_cost_effects_with_a_sigil_beside_it() -> void:
	var candidate := {"id": "skill:costed", "name": "Tide Step", "costs": {"mana": 12}}
	var screen := LinkSupport.deliver_one(self, _arena, _peer, candidate)
	var button := screen._buttons["skill:costed"] as Button
	var text := button.text
	var effects := SkillReadout.listing(TestSupport.make_skill(candidate))["effects"] as String
	assert_int(text.find("Tide Step")).is_less(text.find("12 mana"))
	assert_int(text.find("12 mana")).is_less(text.find(effects))
	assert_str(text.split("\n")[0]).is_equal("Tide Step  •  12 mana")

	var views := button.find_children("*", "SigilView", false, false)
	assert_int(views.size()).is_equal(1)
	assert_dict((views[0] as SigilView).sigil).is_equal(
		SkillSigil.compose(TestSupport.make_skill(candidate))
	)
	var margin := button.get_theme_stylebox("normal").get_margin(SIDE_LEFT)
	assert_float(margin).is_greater_equal((views[0] as SigilView).custom_minimum_size.x)
	screen.queue_free()


func test_a_menu_card_for_a_free_skill_shows_only_name_and_effects() -> void:
	var candidate := {"id": "skill:free", "name": "Tide Step"}
	var screen := LinkSupport.deliver_one(self, _arena, _peer, candidate)
	var button := screen._buttons["skill:free"] as Button
	assert_str(button.text.split("\n")[0]).is_equal("Tide Step")
	assert_str(button.text).not_contains("mana")
	screen.queue_free()


func test_a_sigil_is_never_shown_without_a_name() -> void:
	var button := Button.new()
	add_child(button)
	auto_free(button)
	var skill := TestSupport.make_skill()
	assert_object(SigilButton.attach(button, skill)).is_null()
	button.text = "Named"
	assert_object(SigilButton.attach(button, {"name": "Bare"})).is_null()
	assert_object(SigilButton.attach(button, skill)).is_not_null()
	assert_object(SigilButton.attach(button, skill)).is_null()

	var loose: Button = auto_free(Button.new())
	loose.text = "Not in tree"
	assert_object(SigilButton.attach(loose, skill)).is_null()


func test_the_menu_rebuild_leaves_no_orphan_sigil() -> void:
	var screen := LinkSupport.deliver_one(
		self, _arena, _peer, {"id": "skill:one", "name": "One", "trigger": "dodge_burst"}
	)
	var old_views := screen.find_children("*", "SigilView", true, false)
	assert_int(old_views.size()).is_equal(1)

	# A rebuild while open: the old sigil is detached and freed at once, not left on its button.
	screen._rebuild()
	for view: Node in old_views:
		assert_object(view.get_parent()).is_null()
	assert_int(screen.find_children("*", "SigilView", true, false).size()).is_equal(1)

	# A close then a reopen clears `_buttons`; the rebuild still releases by walking the panel.
	var reopened_views := screen.find_children("*", "SigilView", true, false)
	screen._reset_state()
	screen._rebuild()
	for view: Node in reopened_views:
		assert_object(view.get_parent()).is_null()
	await get_tree().process_frame
	for view: Node in old_views:
		assert_bool(is_instance_valid(view)).is_false()
	for view: Node in reopened_views:
		assert_bool(is_instance_valid(view)).is_false()
	screen.queue_free()


func test_a_sigil_dims_with_a_disabled_button() -> void:
	var button: Button = auto_free(Button.new())
	button.text = "Dim"
	add_child(button)
	var view := SigilButton.attach(button, TestSupport.make_skill())
	assert_object(view).is_not_null()
	button.disabled = true
	view._follow_parent()
	assert_bool(view.ink == UITokens.INK_DISABLED).is_true()
	assert_bool(view.frame_ink == UITokens.INK_DISABLED).is_true()


func test_an_upgrade_card_carries_its_cost_and_a_sigil() -> void:
	LedgerSupport.grant_skill(self, ACTOR, HELD_LOOK, 40.0, "Held Look")
	LedgerSupport.grant_skill(self, ACTOR, TIDE, 40.0, "Tide Step")
	LedgerSupport.grant_skill(self, ACTOR, ANSWER, 40.0, "Answering Cut")
	var frame := ContractFixtures.link_message_fixture(self, "valid", OFFER_FIXTURE)
	var candidates: Array = frame["payload"]["candidates"]
	for candidate: Dictionary in candidates:
		if candidate["id"] == HELD_GAZE:
			candidate["costs"] = {"mana": 12}
	var screen := await _present_fixture_offer(candidates)

	var button := screen._buttons[HELD_GAZE] as Button
	assert_str(button.text.split("\n")[0]).is_equal(
		"Evolve Held Look into Held Gaze" + EffectsSummary.MANA_SEPARATOR + "12 mana"
	)
	assert_str(button.text).ends_with("Replaces Held Look")
	var views := button.find_children("*", "SigilView", false, false)
	assert_int(views.size()).is_equal(1)
	assert_dict((views[0] as SigilView).sigil).is_equal(
		SkillSigil.compose(_candidate_named(candidates, HELD_GAZE))
	)
	screen.queue_free()


func test_canned_entry_and_second_pick_buttons_carry_no_sigil() -> void:
	LedgerSupport.grant_skill(self, ACTOR, HELD_LOOK, 40.0, "Held Look")
	LedgerSupport.grant_skill(self, ACTOR, TIDE, 40.0, "Tide Step")
	LedgerSupport.grant_skill(self, ACTOR, ANSWER, 40.0, "Answering Cut")
	var frame := ContractFixtures.link_message_fixture(self, "valid", OFFER_FIXTURE)
	var screen := await _present_fixture_offer(frame["payload"]["candidates"])

	# The second pick an evolve entry opens: its options are ids and names, so it draws no sigil.
	var entry := {"entry": LevelUpEntries.KIND_EVOLVE, "skill_ids": [HELD_LOOK]}
	assert_bool(LevelUpEntries.is_entry(entry)).is_true()
	screen._open_second_pick(entry)
	assert_int(screen.find_children("*", "SigilView", true, false).size()).is_equal(0)
	screen._leave_second_pick()

	# Canned upgrades: reached through a grant that never arrives, as the upgrade-pick suite does.
	screen.choose(HELD_GAZE)
	TestSupport.back_date_grant(_arena, ACTOR)
	await TestSupport.advance_one_physics_frame(self)
	var canned := TestSupport.canned_ids(_arena)
	assert_array(screen._buttons.keys()).contains(canned)
	for id: String in canned:
		var canned_button := screen._buttons[id] as Button
		assert_int(canned_button.find_children("*", "SigilView", false, false).size()).is_equal(0)
	screen.queue_free()


func _candidate_named(candidates: Array, id: String) -> Dictionary:
	for candidate: Dictionary in candidates:
		if candidate["id"] == id:
			return candidate
	return {}


## Opens the menu on a due offer whose candidates are `candidates`, as the upgrade-pick suite does.
func _present_fixture_offer(candidates: Array) -> LevelUpScreen:
	# An upgrade offer is due on a skill-XP refresh, then answered against its live id, as the
	# upgrade-pick suite does: the refresh first, then the candidates.
	# `before_test` already put this actor in the arena, so the refresh reaches that player.
	LinkSupport.connect_oracle_link()
	var player := _player
	LinkSupport.deliver_skill_xp_refresh(_peer, ACTOR, 5, 5)
	await TestSupport.advance_one_physics_frame(self)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, ACTOR)
	assert_str(offer_id).is_not_empty()
	LinkSupport.deliver_offer(
		_peer, {"offer_id": offer_id, "candidates": candidates, "exhausted": false}
	)
	var screen := player._level_up_screen()
	assert_bool(screen.is_open()).is_true()
	return screen
