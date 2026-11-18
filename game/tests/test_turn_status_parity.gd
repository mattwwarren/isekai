extends GdUnitTestSuite

## RFC 0018 A3 / R4 (#1080): the battle bar and the touch status line say the
## same thing for the same state. The shared intent, the separator and the
## sentence-case verb labels match. The touch line carries no `ROUND n` and no
## `target:` (phone width), so the parity checks are `contains` on the shared
## intent, not `is_equal` on the whole line.
##
## Pure: the players here stand outside an arena, so the pending-strike count is
## 0 and the fire preview is absent. The glossary's "Status states" table is read
## through `PlainSweep` and compared row for row.

const PlainSweep = preload("res://tests/test_plain_words.gd")
const SECTION := "## Effect lines, stat names and status wording"
const EM_DASH := "—"


func _player() -> PlayerActor:
	return auto_free(TestSupport.make_player())


func test_intent_literals_are_the_glossary_wording() -> void:
	assert_str(TurnStatus.SEP).is_equal("  •  ")
	assert_str(TurnStatus.INTENT_WAIT).is_equal("ENEMY RESPONSE  •  wait")
	assert_str(TurnStatus.INTENT_AWAY).is_equal("AWAY  •  act to rejoin")
	assert_str(TurnStatus.intent_text(TurnStatus.State.INCOMING, 2)).is_equal(
		"INCOMING STRIKE ×2  •  answer the tell"
	)
	assert_str(TurnStatus.INTENT_YOUR_TURN).is_equal("YOUR TURN  •  choose an action")


func test_no_status_literal_carries_an_em_dash() -> void:
	for intent: String in [
		TurnStatus.INTENT_WAIT,
		TurnStatus.INTENT_AWAY,
		TurnStatus.intent_text(TurnStatus.State.INCOMING, 1),
		TurnStatus.INTENT_YOUR_TURN,
	]:
		assert_str(intent).not_contains(EM_DASH)
		assert_str(intent).contains(TurnStatus.SEP)


func test_state_orders_away_then_wait_then_incoming_then_your_turn() -> void:
	var player := _player()
	assert_int(TurnStatus.state_for(player, false, 0)).is_equal(TurnStatus.State.WAIT)
	assert_int(TurnStatus.state_for(player, true, 0)).is_equal(TurnStatus.State.YOUR_TURN)
	assert_int(TurnStatus.state_for(player, true, 2)).is_equal(TurnStatus.State.INCOMING)
	player.turn_idle_protected = true
	assert_int(TurnStatus.state_for(player, true, 2)).is_equal(TurnStatus.State.AWAY)
	assert_int(TurnStatus.state_for(player, false, 0)).is_equal(TurnStatus.State.AWAY)


## #1174: the bar clips the end of the line, so the target (also ringed on the field) goes
## last and the player's own choices (infusion, hold) come before it.
func test_battle_line_orders_round_intent_infusion_hold_then_target() -> void:
	var intent := TurnStatus.INTENT_YOUR_TURN
	assert_str(TurnStatus.battle_line(3, intent, "Husk", "", false)).is_equal(
		"ROUND 3  •  YOUR TURN  •  choose an action  •  target: Husk"
	)
	assert_str(TurnStatus.battle_line(3, intent, "Husk", "heat", true)).is_equal(
		"ROUND 3  •  YOUR TURN  •  choose an action  •  infusing: heat  •  holding  •  target: Husk"
	)
	assert_str(TurnStatus.battle_line(3, intent, "Husk", "heat", false)).is_equal(
		"ROUND 3  •  YOUR TURN  •  choose an action  •  infusing: heat  •  target: Husk"
	)
	assert_str(TurnStatus.battle_line(3, intent, "Husk", "", true)).is_equal(
		"ROUND 3  •  YOUR TURN  •  choose an action  •  holding  •  target: Husk"
	)


## With heat armed and hold on, the long name is the last thing on the line (the old order
## ended in `holding`, so an unarmed, unheld case would prove nothing).
func test_battle_line_ends_with_a_long_target_name_when_armed_and_holding() -> void:
	var intent := TurnStatus.INTENT_YOUR_TURN
	var target_name := "Warden of the Drowned Bell-Tower Stair"
	assert_str(TurnStatus.battle_line(3, intent, target_name, "heat", true)).ends_with(
		"target: " + target_name
	)


func test_touch_line_has_the_intent_and_no_round_or_target() -> void:
	var player := _player()
	var text := TurnStatus.touch_text(player, true, "", null)
	assert_str(text).is_equal(TurnStatus.INTENT_YOUR_TURN)
	assert_str(text).not_contains("ROUND")
	assert_str(text).not_contains("target:")
	assert_str(TurnStatus.touch_text(player, true, "STRIKE", null)).is_equal(
		TurnStatus.INTENT_YOUR_TURN + TurnStatus.SEP + "STRIKE"
	)


## Desktop and touch read the same intent in every state, the protected body
## included (A1: touch now says AWAY too).
func test_desktop_and_touch_share_the_intent_in_every_state() -> void:
	var player := _player()
	for protected: bool in [false, true]:
		for can_choose: bool in [false, true]:
			player.turn_idle_protected = protected
			var state := TurnStatus.state_for(player, can_choose, 0)
			var intent := TurnStatus.intent_text(state, 0)
			assert_str(TurnStatus.battle_line(1, intent, "none", "", false)).contains(intent)
			assert_str(TurnStatus.touch_text(player, can_choose, "", null)).contains(intent)


func test_touch_verb_labels_are_sentence_case_and_social_menu_keeps_social() -> void:
	for verb: String in ["strike", "observe", "dodge", "block", "jump"]:
		assert_str(TouchControls.BUTTON_LABELS[verb]).is_equal(verb.capitalize())
	assert_str(TouchControls.BUTTON_LABELS["social_menu"]).is_equal("Social")


## The glossary's "Status states" table matches the code, row for row.
func test_glossary_status_states_table_matches_turn_status() -> void:
	var rows := _table(["State", "Say"])
	var say := {}
	for row: Array in rows:
		say[row[0]] = row[1]
	assert_str(say["wait"]).is_equal(TurnStatus.INTENT_WAIT)
	assert_str(say["away"]).is_equal(TurnStatus.INTENT_AWAY)
	assert_str(say["incoming"].replace("%d", "2")).is_equal(
		TurnStatus.intent_text(TurnStatus.State.INCOMING, 2)
	)
	assert_str(say["your turn"]).is_equal(TurnStatus.INTENT_YOUR_TURN)
	assert_str(say["round"]).is_equal(TurnStatus.ROUND_PREFIX)
	assert_str("  %s  " % say["separator"]).is_equal(TurnStatus.SEP)


## The rows of the first glossary table in the section whose header starts with
## `header`, each row as its cells.
func _table(header: Array) -> Array:
	var section := PlainSweep.section_text(PlainSweep.glossary_source(), SECTION)
	for table: Dictionary in PlainSweep.glossary_tables(section):
		var cells: Array = table["header"]
		if cells.size() >= header.size() and cells.slice(0, header.size()) == header:
			return table["rows"]
	return []
