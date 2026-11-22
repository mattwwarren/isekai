extends GdUnitTestSuite

## #1172 (D-PREDICT, D-SELF, D-PLAIN): why a held skill did not fire. `FirePreview.why` is a
## read-only classifier over `EffectInterpreter.select_fired`'s own inputs, so it cannot drift
## from the authority on order or mana. One reason per non-firing held skill: not armed, not
## enough mana, fires next turn, or trigger not met yet (with the one verb that completes it
## when the matcher can tell). Only the local player's own body reads (D-SELF). Scaffolding
## follows `test_fire_preview.gd`.

const PlainSweep = preload("res://tests/test_plain_words.gd")
const A := "skill:wa"
const B := "skill:wb"
const C := "skill:wc"
const D := "skill:wd"
const E := "skill:we"
const NAME := "Tide Step"
const SECTION := "## Fire preview wording"
const STRIKE_MOTIF := "mined:why_striker"

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	var fight := TestSupport.make_combat_arena(_arena)
	_player = auto_free(fight["player"])
	_enemy = fight["enemy"]
	_arena.run_state.run_seed = 1
	_arena.turn_controller.enabled = true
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


func _dodges(count: int) -> void:
	for _index in count:
		TestSupport.resolve_dodge(_player)


func _reasons(rows: Array) -> Dictionary:
	var out := {}
	for row: Dictionary in rows:
		out[row["id"]] = row["reason"]
	return out


func _ids(rows: Array) -> Array:
	var out: Array = []
	for row: Dictionary in rows:
		out.append(row["id"])
	return out


func _row(rows: Array, skill_id: String) -> Dictionary:
	for row: Dictionary in rows:
		if row["id"] == skill_id:
			return row
	return {}


func _register_striker() -> void:
	var doc := (
		TestSupport
		. make_motif(
			{
				"id": STRIKE_MOTIF,
				"kind": "frequency",
				"pattern": {"verb": "strike", "count": 1, "span_turns": 1},
			}
		)
	)
	assert_bool(MotifCatalog.register_mined(doc)).is_true()


## Not armed: the body has a hand and the skill is not in it.
func test_a_held_skill_outside_the_armed_hand_reads_not_armed() -> void:
	assert_bool(EffectSupport.seed_hand(_arena, _player, 1)).is_true()
	_grant(A)
	_grant(B)
	_grant(C)
	assert_array(_arena.run_state.armed_hands[_player.actor_id]).is_equal([A, B])

	var rows := FirePreview.why(_player)

	assert_dict(_reasons(rows)).is_equal(
		{A: FirePreview.NOT_YET, B: FirePreview.NOT_YET, C: FirePreview.NOT_ARMED}
	)
	assert_str(_row(rows, C)["text"]).is_equal("%s: not armed" % NAME)
	assert_str(FirePreview.REASON_TEXT[FirePreview.NOT_ARMED]).is_equal(
		ArmedScreen.NOT_ARMED_LABEL.to_lower()
	)


func test_a_body_with_no_hand_has_no_not_armed_row() -> void:
	_grant(A)
	_grant(B)
	_grant(C)
	assert_bool(_arena.run_state.armed_hands.has(_player.actor_id)).is_false()

	var rows := FirePreview.why(_player)

	assert_array(_ids(rows)).is_equal([A, B, C])
	for row: Dictionary in rows:
		assert_str(row["reason"]).is_not_equal(FirePreview.NOT_ARMED)


## Not enough mana: A pays, B breaks the running tally, and every later armed skill goes
## with it, whether its trigger matches (C, a free D) or not (E, which is not yet).
func test_skills_at_and_after_the_mana_break_read_not_enough_mana() -> void:
	_dodges(4)
	assert_bool(EffectSupport.seed_hand(_arena, _player, 16)).is_true()
	_grant(A, "dodge_burst", 60.0)
	_grant(B, "dodge_burst", 60.0)
	_grant(C, "dodge_burst", 10.0)
	_grant(D, "dodge_burst", 0.0)
	_grant(E, "dodge_then_strike", 0.0)
	TestSupport.set_pools(_player, 100.0, 100.0)
	assert_array(_arena.run_state.armed_hands[_player.actor_id]).has_size(5)

	var rows := FirePreview.why(_player)

	assert_array(EffectInterpreter.select_fired(_player)["ids"]).is_equal([A])
	(
		assert_dict(_reasons(rows))
		. is_equal(
			{
				B: FirePreview.NO_MANA,
				C: FirePreview.NO_MANA,
				D: FirePreview.NO_MANA,
				E: FirePreview.NOT_YET,
			}
		)
	)
	assert_str(_row(rows, B)["text"]).is_equal("%s: not enough mana" % NAME)


## Fires next turn: the last move completed the trigger, so the preview agrees with the
## authority's next press, and a steadily firing skill has no row.
func test_a_trigger_the_last_move_completed_reads_fires_next_turn() -> void:
	_grant(A)
	_dodges(3)
	TestSupport.set_pools(_player, 100.0, 100.0)

	var rows := FirePreview.why(_player)

	assert_dict(_reasons(rows)).is_equal({A: FirePreview.NEXT_TURN})
	assert_str(_row(rows, A)["text"]).is_equal("%s: fires next turn" % NAME)
	var event := TestSupport.resolve_dodge(_player)
	assert_array(event[ContractVocabulary.EVENT_SKILLS_FIRED_FIELD]).contains([A])
	TestSupport.set_pools(_player, 100.0, 100.0)
	assert_array(FirePreview.why(_player)).is_empty()


func test_the_verb_probe_leaves_a_fresh_frequency_trigger_bare() -> void:
	_grant(A)
	for prior in [0, 1]:
		EventSink.clear()
		_dodges(prior)
		var row := _row(FirePreview.why(_player, true), A)
		assert_str(row["reason"]).is_equal(FirePreview.NOT_YET)
		assert_str(row["verb"]).is_empty()
		assert_str(row["text"]).is_equal("%s: trigger not met yet" % NAME)


func test_the_verb_probe_names_dodge_after_two_dodges() -> void:
	_grant(A)
	_dodges(2)

	var row := _row(FirePreview.why(_player, true), A)

	assert_str(row["verb"]).is_equal("dodge")
	assert_str(row["text"]).is_equal("%s: trigger not met yet, needs dodge" % NAME)
	assert_str(_row(FirePreview.why(_player, false), A)["text"]).is_equal(
		"%s: trigger not met yet" % NAME
	)


## The hypothetical next move carries the body's own next turn (D-WALL): after a long idle
## stretch of turns, a dodge would land outside `dodge_burst`'s span, so no verb completes it.
func test_the_probe_stamps_the_hypothetical_move_with_the_bodys_own_turns() -> void:
	_grant(A)
	_dodges(2)
	assert_str(_row(FirePreview.why(_player, true), A)["verb"]).is_equal("dodge")

	_player.turns_taken += 10

	assert_str(_row(FirePreview.why(_player, true), A)["verb"]).is_empty()


func test_a_count_one_mined_frequency_names_its_verb_with_no_history() -> void:
	_register_striker()
	_grant(A, STRIKE_MOTIF)

	var row := _row(FirePreview.why(_player, true), A)

	assert_str(row["reason"]).is_equal(FirePreview.NOT_YET)
	assert_str(row["text"]).is_equal("%s: trigger not met yet, needs strike" % NAME)


func test_a_sequence_names_its_second_step_after_the_first() -> void:
	_grant(A, "dodge_then_strike")
	assert_str(_row(FirePreview.why(_player, true), A)["verb"]).is_empty()

	_dodges(1)

	var row := _row(FirePreview.why(_player, true), A)
	assert_str(row["text"]).is_equal("%s: trigger not met yet, needs strike" % NAME)


func test_a_social_trigger_names_the_closing_verb_after_the_opening_one() -> void:
	_grant(A, "observe_then_persuade")
	assert_str(_row(FirePreview.why(_player, true), A)["verb"]).is_empty()

	EffectSupport.press(_player, VerbParams.OBSERVE, {"target": _enemy})

	assert_str(_row(FirePreview.why(_player, true), A)["verb"]).is_equal("persuade")


func test_the_probe_reuses_the_newest_events_target() -> void:
	var other: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(
			_arena, "enemy:far", _player.global_position + Vector2(60, 0)
		)
	)
	other.set_physics_process(false)
	_grant(A, "observe_then_persuade")
	EffectSupport.press(_player, VerbParams.OBSERVE, {"target": _enemy})
	EffectSupport.press(_player, VerbParams.OBSERVE, {"target": other})

	assert_str(_row(FirePreview.why(_player, true), A)["verb"]).is_equal("persuade")


func test_a_context_trigger_is_always_bare() -> void:
	_grant(A, "dodge_low_hp")
	for prior in [0, 2]:
		EventSink.clear()
		_dodges(prior)
		var row := _row(FirePreview.why(_player, true), A)
		assert_str(row["reason"]).is_equal(FirePreview.NOT_YET)
		assert_str(row["verb"]).is_empty()


func test_an_unknown_trigger_is_not_yet_and_bare() -> void:
	_grant(A, "mined:not_registered")

	var row := _row(FirePreview.why(_player, true), A)

	assert_str(row["reason"]).is_equal(FirePreview.NOT_YET)
	assert_str(row["verb"]).is_empty()


## The probe works on a copy: the ring is never appended to.
func test_the_probe_never_touches_the_event_sink() -> void:
	_register_striker()
	_grant(A)
	_grant(B, "dodge_then_strike")
	_grant(C, STRIKE_MOTIF)
	_dodges(2)
	var before: Array = EventSink.events().duplicate()

	for skill in SkillLedger.skills_for(_player.actor_id):
		EffectInterpreter.completing_verb(_player, skill)
	FirePreview.why(_player, true)

	assert_int(EventSink.events().size()).is_equal(before.size())
	assert_array(EventSink.events()).is_equal(before)


func test_why_writes_no_gate_fail_stamp() -> void:
	_dodges(4)
	_grant(A, "dodge_burst", 20.0)
	_grant(B, "dodge_burst", 20.0)
	TestSupport.set_pools(_player, 5.0, 5.0)

	FirePreview.why(_player, true)

	assert_str(_player.last_skill_mana_gate_fail_id).is_empty()


## Fired ids plus the rows that are not "next turn" are the held set, with no overlap.
func test_fired_ids_and_the_non_next_turn_rows_cover_the_held_set_exactly() -> void:
	_dodges(4)
	assert_bool(EffectSupport.seed_hand(_arena, _player, 6)).is_true()
	_grant(A, "dodge_burst", 60.0)
	_grant(B, "dodge_burst", 60.0)
	_grant(C, "dodge_then_strike")
	_grant(D)
	TestSupport.set_pools(_player, 100.0, 100.0)

	var fired: Array = EffectInterpreter.select_fired(_player)["ids"]
	var rows := FirePreview.why(_player)
	var covered: Array = fired.duplicate()
	for row: Dictionary in rows:
		if row["reason"] != FirePreview.NEXT_TURN:
			covered.append(row["id"])
	var held: Array = []
	for skill: Dictionary in SkillLedger.skills_for(_player.actor_id):
		held.append(skill["id"])
	covered.sort()
	held.sort()

	assert_array(covered).is_equal(held)
	assert_array(FirePreview.read(_player)["ids"]).is_equal(fired)
	var event := TestSupport.resolve_dodge(_player)
	assert_array(event[ContractVocabulary.EVENT_SKILLS_FIRED_FIELD]).is_equal(fired)


## Rows come back armed first, in armed order, then the unarmed in ledger order.
func test_rows_come_back_in_armed_order_then_ledger_order() -> void:
	assert_bool(EffectSupport.seed_hand(_arena, _player, 1)).is_true()
	_grant(A)
	_grant(B)
	_grant(C)
	_grant(D)
	_arena.run_state.armed_hands[_player.actor_id] = [B, A]

	assert_array(_ids(FirePreview.why(_player))).is_equal([B, A, C, D])


func test_the_reason_is_hidden_from_every_body_but_the_local_player() -> void:
	_grant(A)
	assert_array(FirePreview.why(null)).is_empty()
	assert_array(FirePreview.why(_enemy)).is_empty()
	var boss: Actor = auto_free(Actor.new())
	boss.actor_id = FloorSpawner.BOSS_ACTOR_ID
	assert_array(FirePreview.why(boss)).is_empty()
	var outside: PlayerActor = auto_free(TestSupport.make_player("player:outside"))
	assert_bool(EffectSupport.grant_costed(outside, B, [EffectSupport.range_effect(1.0)])).is_true()
	assert_array(FirePreview.why(outside)).is_empty()

	assert_array(_ids(FirePreview.why(_player))).is_equal([A])


func test_the_line_with_why_is_the_plain_line_when_holding_or_with_no_rows() -> void:
	var preview := {"ids": [], "names": [], "mana": 0.0}
	var rows := [
		{"id": A, "text": "One: not armed"},
		{"id": B, "text": "Two: not enough mana"},
		{"id": C, "text": "Three: fires next turn"},
	]

	assert_str(FirePreview.line_with_why(preview, true, rows)).is_equal(
		FirePreview.line(preview, true)
	)
	assert_str(FirePreview.line_with_why(preview, false, [])).is_equal(
		FirePreview.line(preview, false)
	)
	assert_str(FirePreview.line_with_why(preview, false, rows)).is_equal(
		FirePreview.line(preview, false) + "  •  One: not armed +2 more"
	)
	assert_str(FirePreview.line_with_why(preview, false, rows.slice(0, 1))).is_equal(
		FirePreview.line(preview, false) + "  •  One: not armed"
	)


## #1190: the short word for each reason, `name: short`; `needs <verb>` when the row has one.
func test_the_short_text_is_the_row_name_and_its_short_word() -> void:
	var cases := [
		[{"name": "One", "reason": FirePreview.NOT_ARMED, "verb": ""}, "One: unarmed"],
		[{"name": "One", "reason": FirePreview.NO_MANA, "verb": ""}, "One: no mana"],
		[{"name": "One", "reason": FirePreview.NEXT_TURN, "verb": ""}, "One: next turn"],
		[{"name": "One", "reason": FirePreview.NOT_YET, "verb": ""}, "One: not yet"],
		[{"name": "One", "reason": FirePreview.NOT_YET, "verb": "strike"}, "One: needs strike"],
		[{"name": "One", "text": "One: SENTINEL"}, "One: SENTINEL"],
		[{"name": "One", "reason": "unknown", "text": "One: odd"}, "One: odd"],
	]
	for case: Array in cases:
		assert_str(FirePreview.short_text(case[0])).is_equal(case[1])


## #1190: the fit ladder. Full form where it fits, then count-first after `fires:`, then
## reason-first. Measured at 8 px a character.
func test_fit_line_walks_full_then_count_first_then_reason_first() -> void:
	var measure: Callable = func(s: String) -> float: return float(s.length()) * 8.0
	var preview := {"ids": [], "names": [], "mana": 0.0}
	var base := FirePreview.line(preview, false)
	var rows := [
		{"name": "One", "reason": FirePreview.NOT_ARMED, "verb": "", "text": "One: not armed"},
		{"name": "Two", "reason": FirePreview.NO_MANA, "verb": "", "text": "Two: not enough mana"},
		{
			"name": "Six",
			"reason": FirePreview.NEXT_TURN,
			"verb": "",
			"text": "Six: fires next turn"
		},
	]
	var one := rows.slice(0, 1)
	for group: Array in [rows, one]:
		var full := FirePreview.line_with_why(preview, false, group)
		assert_str(FirePreview.fit_line(preview, false, group, 1.0e6, measure)).is_equal(full)
		(
			assert_str(FirePreview.fit_line(preview, false, group, measure.call(full), measure))
			. is_equal(full)
		)

	var segment := "+2 · One: unarmed"
	var tier_two := base + "  •  " + segment
	var full_w: float = measure.call(FirePreview.line_with_why(preview, false, rows))
	assert_float(measure.call(tier_two)).is_less(full_w)
	assert_str(FirePreview.fit_line(preview, false, rows, full_w - 1.0, measure)).is_equal(tier_two)
	(
		assert_str(FirePreview.fit_line(preview, false, rows, measure.call(tier_two), measure))
		. is_equal(tier_two)
	)
	var tier_three := segment + "  •  " + base
	var tight: float = measure.call(tier_two) - 1.0
	assert_str(FirePreview.fit_line(preview, false, rows, tight, measure)).is_equal(tier_three)
	# A zero or negative budget with a valid measure is the tightest case: reason-first.
	assert_str(FirePreview.fit_line(preview, false, rows, 0.0, measure)).is_equal(tier_three)
	assert_str(FirePreview.fit_line(preview, false, rows, -1.0, measure)).is_equal(tier_three)
	for text: String in [tier_two, tier_three]:
		assert_str(text).contains(segment)
	assert_str(tier_three.left(segment.length())).is_equal(segment)

	# One row has no count in any tier.
	assert_str(FirePreview.fit_line(preview, false, one, 0.0, measure)).is_equal(
		"One: unarmed  •  " + base
	)
	var one_two := base + "  •  One: unarmed"
	assert_str(FirePreview.fit_line(preview, false, one, measure.call(one_two), measure)).is_equal(
		one_two
	)


func test_fit_line_stands_down_while_holding_with_no_rows_or_no_measure() -> void:
	var measure: Callable = func(s: String) -> float: return float(s.length()) * 8.0
	var preview := {"ids": [], "names": [], "mana": 0.0}
	var rows := [
		{"name": "One", "reason": FirePreview.NOT_ARMED, "verb": "", "text": "One: not armed"},
		{"name": "Two", "reason": FirePreview.NO_MANA, "verb": "", "text": "Two: not enough mana"},
	]
	assert_str(FirePreview.fit_line(preview, true, rows, 0.0, measure)).is_equal(
		FirePreview.line(preview, true)
	)
	assert_str(FirePreview.fit_line(preview, false, [], 0.0, measure)).is_equal(
		FirePreview.line(preview, false)
	)
	assert_str(FirePreview.fit_line(preview, false, rows, 0.0, Callable())).is_equal(
		FirePreview.line_with_why(preview, false, rows)
	)


func test_the_tooltip_has_one_line_per_row() -> void:
	var rows := [{"text": "One: not armed"}, {"text": "Two: trigger not met yet, needs dodge"}]

	assert_str(FirePreview.why_tooltip(rows)).is_equal(
		"One: not armed\nTwo: trigger not met yet, needs dodge"
	)
	assert_str(FirePreview.why_tooltip([])).is_empty()


## The glossary's "Fire preview wording" table matches the code, row for row.
func test_glossary_fire_preview_wording_matches_the_code() -> void:
	var say := {}
	var section := PlainSweep.section_text(PlainSweep.glossary_source(), SECTION)
	for table: Dictionary in PlainSweep.glossary_tables(section):
		var cells: Array = table["header"]
		if cells.size() >= 2 and cells.slice(0, 2) == ["Key", "Say"]:
			for row: Array in table["rows"]:
				say[row[0]] = row[1]
	(
		assert_array(say.keys())
		. is_equal(
			[
				"not_armed",
				"no_mana",
				"next_turn",
				"not_yet",
				"needs",
				"row",
				"more",
				"separator",
				"short_not_armed",
				"short_no_mana",
				"short_next_turn",
				"short_not_yet",
				"short_needs",
				"count",
				"count_sep",
			]
		)
	)
	assert_str(say["short_not_armed"]).is_equal(FirePreview.SHORT_TEXT[FirePreview.NOT_ARMED])
	assert_str(say["short_no_mana"]).is_equal(FirePreview.SHORT_TEXT[FirePreview.NO_MANA])
	assert_str(say["short_next_turn"]).is_equal(FirePreview.SHORT_TEXT[FirePreview.NEXT_TURN])
	assert_str(say["short_not_yet"]).is_equal(FirePreview.SHORT_TEXT[FirePreview.NOT_YET])
	assert_str(say["short_needs"]).is_equal(FirePreview.SHORT_NEEDS_FORMAT)
	assert_str(say["count"]).is_equal(FirePreview.COUNT_FORMAT)
	assert_str(" %s " % say["count_sep"]).is_equal(FirePreview.COUNT_SEP)
	assert_str(say["not_armed"]).is_equal(FirePreview.REASON_TEXT[FirePreview.NOT_ARMED])
	assert_str(say["no_mana"]).is_equal(FirePreview.REASON_TEXT[FirePreview.NO_MANA])
	assert_str(say["next_turn"]).is_equal(FirePreview.REASON_TEXT[FirePreview.NEXT_TURN])
	assert_str(say["not_yet"]).is_equal(FirePreview.REASON_TEXT[FirePreview.NOT_YET])
	assert_str(say["needs"]).is_equal(FirePreview.NEEDS_FORMAT)
	assert_str(say["row"]).is_equal(FirePreview.ROW_FORMAT)
	assert_str(say["more"]).is_equal(FirePreview.MORE_FORMAT)
	assert_str("  %s  " % say["separator"]).is_equal(FirePreview.WHY_SEP)
	assert_str(FirePreview.WHY_SEP).is_equal(TurnStatus.SEP)


func test_the_window_helper_is_the_old_window_over_the_sink() -> void:
	_dodges(4)
	for turns in [0, 1, 3]:
		(
			assert_array(EffectInterpreter._window_in(EventSink.events(), _player.actor_id, turns))
			. is_equal(EffectInterpreter._window_for(_player.actor_id, turns))
		)


func test_a_trigger_matched_before_the_newest_move_is_false_with_no_events() -> void:
	_grant(A)
	var skill: Dictionary = SkillLedger.skills_for(_player.actor_id)[0]

	assert_bool(EffectInterpreter.trigger_matched_before_newest(_player, skill)).is_false()
	assert_bool(EffectInterpreter.trigger_matches(_player, skill)).is_false()
	_dodges(3)
	assert_bool(EffectInterpreter.trigger_matches(_player, skill)).is_true()
	assert_bool(EffectInterpreter.trigger_matched_before_newest(_player, skill)).is_false()
	_dodges(1)
	assert_bool(EffectInterpreter.trigger_matched_before_newest(_player, skill)).is_true()
