extends GdUnitTestSuite

## Live full-run bot with the turn clock ON (RFC 0016 T1, #1025): the pace report
## is read off a real battle on `04_no_boss.json`, whose husks stand in the rooms
## the bot visits. The bossless-descent template never switches the clock on, so
## this is the first live-bot suite that fights under it.
##
## `FullRunBot._finish()` calls `get_tree().quit()` unless `quit_on_finish` is
## false, so every bot here sets it false and the suite observes `last_result`.

const _MAX_PHYSICS_TICKS := 6000
const _FIXTURE := "%s/fixtures/floor/valid/04_no_boss.json"
const _LEDGER := "res://tests/fixtures/ledger_2026-11-12_run.json"

const _CLASH_FIELDS := [
	"strikes_landed",
	"strikes_softened",
	"strikes_missed",
	"strikes_turned",
	"rung_turned",
	"rung_stumble",
	"rung_chip",
	"rung_backlash",
	"hostiles",
	"downings",
	"dodges",
	"blocks",
	"openings_spent",
]
const _COST_FIELDS := ["hp_lost", "hp_healed", "heal_wasted", "body_spent", "body_refunded"]

var _fixture_path := _FIXTURE % ContractLoader.contract_dir()


func before_test() -> void:
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()


func after_test() -> void:
	for action in FullRunBot.MOVE_ACTIONS:
		Input.action_release(action)
	SkillLedger.clear()
	EventSink.clear()
	TestSupport.reset_oracle_link()
	TestSupport.assert_input_flag_clear(self)


## One complete bot run on a fresh arena. `seed_doc`, when not empty, is seeded
## into the body's ledger before the bot starts (a synthetic doc, never a file).
## Returns `{result, enemy_turns, player_id}` and the listener's own counts; the arena
## and bot are freed before returning, so two runs in one case cannot share a listener.
## `armed_ids`, when an Array, is the body's armed hand, set after the ledger is seeded
## (#1172); null leaves it with no hand.
## `lines` is the preview line (`line_with_why`) the body would read at each PLAYER phase.
## `durable` gives the body a roomy hp ceiling: a bot with no firing skill is otherwise downed
## and dies on the held-skill keep-or-lose panel, which the bot never answers, so it would stall.
## `defend` and `clash` are the opt-in defence and the clash it earns openings in (#1282).
func _run(
	ledger_path: String = "",
	seed_doc: Dictionary = {},
	armed_ids: Variant = null,
	durable := false,
	defend := false,
	clash := false
) -> Dictionary:
	EventSink.clear()
	SkillLedger.clear()
	var arena: Arena = TestSupport.make_arena()
	add_child(arena)
	arena.turn_controller.enabled = true
	arena.clash_enabled = clash
	arena.run_state.start_run(1)
	arena.floor_loader.configure("", "world-1", "", 1)
	arena.build_floor(TestSupport.make_floor_doc(_fixture_path))

	var player: PlayerActor = TestSupport.make_player("player:pace-run")
	arena.actors.add_child(player, true)
	player.global_position = arena.floor_state.entry_room_center()

	var enemy_turns := [0]
	var lines: Array = []
	arena.turn_controller.phase_changed.connect(
		func(phase: TurnBasedCombat.Phase, _turn: int) -> void:
			if phase == TurnBasedCombat.Phase.ENEMY:
				enemy_turns[0] += 1
			elif phase == TurnBasedCombat.Phase.PLAYER:
				lines.append(
					FirePreview.line_with_why(
						FirePreview.read(player), false, FirePreview.why(player, false)
					)
				)
	)

	# The player's own turn-action events, counted here independently of the bot's
	# press filter, so the report's `presses` can be checked against them.
	var presses_seen := [0]
	var strikes_hit := [0]
	var answers: Array = []
	var count_press := func(event: Dictionary) -> void:
		if (
			str(event.get("actor", "")) == player.actor_id
			and TurnBasedCombat.TURN_ACTIONS.has(str(event.get("verb", "")))
		):
			presses_seen[0] += 1
			if str(event.get("verb", "")) in [VerbParams.DODGE, VerbParams.BLOCK]:
				answers.append([event["verb"], event["outcome"]])
			if (
				str(event.get("verb", "")) == VerbParams.STRIKE
				and str(event.get("outcome", "")) == "success"
			):
				strikes_hit[0] += 1
	EventSink.event_submitted.connect(count_press)

	if not seed_doc.is_empty():
		assert_str(FullRunLedger.seed_from_doc(player.actor_id, seed_doc)).is_empty()
	if armed_ids is Array:
		arena.run_state.armed_hands[player.actor_id] = armed_ids
	if durable:
		player.hp_max = TestSupport.ROOMY_CEILING
		player.hp = TestSupport.ROOMY_CEILING

	var bot := FullRunBot.new()
	bot.actor = player
	bot.seed_value = 1
	bot.floors_to_clear = 1
	bot.quit_on_finish = false
	bot.ledger_path = ledger_path
	bot.defend = defend
	add_child(bot)

	for _tick in _MAX_PHYSICS_TICKS:
		await TestSupport.advance_one_physics_frame(self)
		if bot._finished:
			break

	EventSink.event_submitted.disconnect(count_press)
	var out := {
		"result": bot.last_result.duplicate(true),
		"enemy_turns": enemy_turns[0],
		"presses_seen": presses_seen[0],
		"strikes_hit": strikes_hit[0],
		"answers": answers,
		"player_id": player.actor_id,
		"turn_index": arena.turn_controller.turn_index,
		"lines": lines,
	}
	remove_child(bot)
	bot.free()
	remove_child(arena)
	arena.free()
	return out


## The seeded strike skill of #1025: a mined `strike` frequency trigger of count 1, so any
## strike completes it.
func _striker_doc() -> Dictionary:
	var striker := (
		TestSupport
		. make_motif(
			{
				"id": "mined:pace_striker",
				"kind": "frequency",
				"pattern": {"verb": "strike", "count": 1, "span_turns": 1},
			}
		)
	)
	var skill := TestSupport.make_effect_skill(
		[EffectSupport.strike_effect("heat", 1.25)],
		{"id": "skill:pace", "trigger": "mined:pace_striker", "costs": {}, "proficiency": 100.0}
	)
	return LedgerSupport.ledger_doc([skill], [striker], {"skill:pace": 100.0})


## `ends[].not_fired[skill_id][reason]` summed over every floor and fight.
func _not_fired_total(report: Dictionary, skill_id: String, reason: String) -> int:
	var total := 0
	for key: String in report:
		for end: Dictionary in report[key]["ends"]:
			var by_reason: Dictionary = (end["not_fired"] as Dictionary).get(skill_id, {})
			total += int(by_reason.get(reason, 0))
	return total


func _sum(report: Dictionary, field: String) -> int:
	var total := 0
	for key: String in report:
		total += int(report[key][field])
	return total


func test_without_the_switch_the_result_ends_in_pace_and_seeds_nothing() -> void:
	var run: Dictionary = await _run()
	var result: Dictionary = run["result"]

	assert_str(str(result["status"])).is_not_empty()
	(
		assert_array(result.keys())
		. is_equal(
			[
				"status",
				"reason",
				"seed",
				"start_floor",
				"floors",
				"target_floors",
				"deaths",
				"ascents",
				"events",
				"event_choices",
				"level_ups",
				"upgrades",
				"path",
				"hp_max",
				"will_max",
				"mana_max",
				"body_max",
				"frames",
				"bottom_answer",
				"pace",
			]
		)
	)
	assert_array(SkillLedger.skills_for(str(run["player_id"]))).is_empty()
	assert_int(_sum(result["pace"], "fights")).is_greater_equal(1)


func test_the_pace_report_is_byte_stable_across_two_runs_with_the_ledger() -> void:
	var first: Dictionary = await _run(_LEDGER)
	var second: Dictionary = await _run(_LEDGER)

	assert_str(str(first["result"]["status"])).is_equal("passed")
	assert_int(_sum(first["result"]["pace"], "fights")).is_greater_equal(1)
	for key: String in first["result"]["pace"]:
		for end: Dictionary in first["result"]["pace"][key]["ends"]:
			assert_bool(end.has("not_fired")).is_true()
		var bucket: Dictionary = first["result"]["pace"][key]
		assert_bool(bucket.has("strikes_landed")).is_true()
		assert_bool(bucket.has("hostiles_per_fight")).is_true()
		# #1288: an offline floor is unranked, so no rank-derived figure appears.
		for row: Dictionary in [bucket] + bucket["ends"]:
			for field: String in ["points", "ranks", "spends", "encounters", "builds"]:
				assert_bool(row.has(field)).override_failure_message(field).is_false()
	assert_str(JSON.stringify(first["result"]["pace"])).is_equal(
		JSON.stringify(second["result"]["pace"])
	)
	var without_pace_first: Dictionary = first["result"].duplicate(true)
	var without_pace_second: Dictionary = second["result"].duplicate(true)
	for run_result: Dictionary in [without_pace_first, without_pace_second]:
		run_result.erase("pace")
		run_result.erase("frames")
	assert_str(JSON.stringify(without_pace_first)).is_equal(JSON.stringify(without_pace_second))


## Boundary reliability: each completed fight has at least one turn, the turns
## summed over every floor equal the battle's own ENEMY emissions, and the battle
## is closed when the run ends.
func test_every_fight_boundary_matches_the_battles_own_turn_count() -> void:
	var run: Dictionary = await _run()
	var pace: Dictionary = run["result"]["pace"]

	assert_int(_sum(pace, "fights")).is_greater_equal(1)
	for key: String in pace:
		for end: Dictionary in pace[key]["ends"]:
			assert_int(int(end["turns"])).is_greater_equal(1)
	assert_int(_sum(pace, "turns")).is_equal(int(run["enemy_turns"]))
	assert_int(_sum(pace, "presses")).is_equal(int(run["presses_seen"]))
	assert_int(_sum(pace, "presses")).is_greater(0)
	assert_int(int(run["turn_index"])).is_equal(0)


## #1216: the report's clash counts agree with the run's own strike events, and each floor is
## the sum of its fights. Softened counts here too, so a reacting hostile does not break it.
func test_strike_outcomes_and_hostiles_add_up_over_a_live_run() -> void:
	var run: Dictionary = await _run()
	var pace: Dictionary = run["result"]["pace"]

	var reached := _sum(pace, "strikes_landed") + _sum(pace, "strikes_softened")
	assert_int(reached).is_greater(0)
	assert_int(reached).is_equal(int(run["strikes_hit"]))
	for key: String in pace:
		var totals := {}
		for end: Dictionary in pace[key]["ends"]:
			assert_int(int(end["hostiles"])).is_greater_equal(1)
			for field: String in _CLASH_FIELDS:
				totals[field] = int(totals.get(field, 0)) + int(end[field])
		for field: String in _CLASH_FIELDS:
			assert_int(int(pace[key][field])).is_equal(int(totals[field]))


func test_a_seeded_strike_skill_fires_on_presses_and_the_unseeded_run_does_not() -> void:
	var doc := _striker_doc()

	var baseline: Dictionary = await _run()
	var seeded: Dictionary = await _run("", doc)

	assert_int(_sum(baseline["result"]["pace"], "skills_fired")).is_equal(0)
	assert_int(_sum(seeded["result"]["pace"], "skills_fired")).is_greater(0)
	var seeded_pace: Dictionary = seeded["result"]["pace"]
	for key: String in seeded_pace:
		if int(seeded_pace[key]["presses"]) > 0:
			assert_float(float(seeded_pace[key]["fires_per_press"])).is_greater(0.0)


## #1172, end to end in turn-based play (D-TURN, no wall clock, D-WALL): a seeded skill in the
## armed hand fires on the bot's presses and is never reported not armed; the same skill held
## unarmed never fires, the pace says `not_armed` for it on each press, and the preview line
## the body reads says so.
func test_an_armed_seeded_skill_fires_in_turn_based_play_and_unarmed_it_does_not() -> void:
	var doc := _striker_doc()

	var armed: Dictionary = await _run("", doc, ["skill:pace"], true)
	var unarmed: Dictionary = await _run("", doc, [], true)

	var armed_pace: Dictionary = armed["result"]["pace"]
	assert_int(_sum(armed_pace, "skills_fired")).is_greater(0)
	assert_int(_not_fired_total(armed_pace, "skill:pace", "not_armed")).is_equal(0)
	var unarmed_pace: Dictionary = unarmed["result"]["pace"]
	assert_int(_sum(unarmed_pace, "skills_fired")).is_equal(0)
	var not_armed := _not_fired_total(unarmed_pace, "skill:pace", "not_armed")
	assert_int(not_armed).is_greater(0)
	assert_int(not_armed).is_less_equal(_sum(unarmed_pace, "presses"))
	var said_so := false
	for line: String in unarmed["lines"]:
		said_so = said_so or line.contains("not armed")
	assert_bool(said_so).is_true()
	for line: String in armed["lines"]:
		assert_str(line).not_contains("not armed")


## The bot counts a press only for a `TURN_ACTIONS` verb (the engine's own test
## for "this verb spends a turn"). The live run never emits a non-turn verb in a
## fight, so the filter is pinned here on a bare bot: a fight is opened by hand,
## a non-turn event and a turn event are emitted, and only the turn one counts.
func test_the_bot_counts_only_turn_action_verbs_as_presses() -> void:
	var player := TestSupport.make_player("player:press-filter")
	add_child(auto_free(player))
	var bot: FullRunBot = auto_free(FullRunBot.new())
	bot.quit_on_finish = false
	bot.actor = player
	add_child(bot)
	bot._pace.begin_fight(0)

	EventSink.event_submitted.emit(
		{
			"actor": player.actor_id,
			"verb": "examine",
			"outcome": "success",
			"target": null,
			"skills_fired": [{}]
		}
	)
	EventSink.event_submitted.emit(
		{
			"actor": player.actor_id,
			"verb": "strike",
			"outcome": "success",
			"target": "e:1",
			"skills_fired": [{}, {}]
		}
	)
	bot._pace.end_fight(0.0, 0.0)

	var floor_report: Dictionary = bot._pace.report()["0"]
	assert_int(floor_report["presses"]).is_equal(1)
	assert_int(floor_report["skills_fired"]).is_equal(2)
	EventSink.clear()


## #1216: the bot hands the pace every event, before its own log filter. A reaction Event need
## not name the player as its target.
func test_the_bot_hands_the_pace_a_reaction_that_does_not_name_the_player() -> void:
	var player := TestSupport.make_player("player:reaction")
	add_child(auto_free(player))
	var bot: FullRunBot = auto_free(FullRunBot.new())
	bot.quit_on_finish = false
	bot.actor = player
	add_child(bot)
	bot._pace.begin_fight(0)

	for event: Dictionary in [
		{"actor": "e:1", "verb": "dodge", "outcome": "success", "target": "e:1"},
		{"actor": player.actor_id, "verb": "strike", "outcome": "fail", "target": "e:1"},
	]:
		EventSink.event_submitted.emit(event)
	bot._pace.end_fight(0.0, 0.0)

	assert_int(bot._pace.report()["0"]["strikes_missed"]).is_equal(1)
	EventSink.clear()


## #1239: `target` is null on an Event with no target. Another body's such Event
## reaches the log filter's second clause.
func test_the_bot_reads_an_event_with_no_target_without_a_script_error() -> void:
	var player := TestSupport.make_player("player:no-target")
	add_child(auto_free(player))
	var bot: FullRunBot = auto_free(FullRunBot.new())
	bot.quit_on_finish = false
	bot.actor = player
	add_child(bot)

	var event := {"actor": "e:1", "verb": "dodge", "outcome": "success", "target": null}
	await assert_error(func() -> void: EventSink.event_submitted.emit(event)).is_success()
	EventSink.clear()


## #1282: with the switch off the bot chooses no dodge and no block, so a default run
## makes the decisions it always made.
func test_without_defend_the_bot_never_dodges_blocks_or_spends_an_opening() -> void:
	var run: Dictionary = await _run("", {}, null, true, false, true)
	var pace: Dictionary = run["result"]["pace"]

	assert_int(_sum(pace, "presses")).is_greater(0)
	assert_array(run["answers"]).is_empty()
	for field: String in ["dodges", "blocks", "openings_spent"]:
		assert_int(_sum(pace, field)).is_equal(0)


## #1282, end to end with the clash on: the bot dodges, blocks and spends an opening it
## earned, still clears the floor, and the counts match the run's own Events.
func test_with_defend_the_bot_dodges_blocks_spends_an_opening_and_still_passes() -> void:
	var run: Dictionary = await _run("", {}, null, true, true, true)
	var pace: Dictionary = run["result"]["pace"]

	assert_str(str(run["result"]["status"])).is_equal("passed")
	assert_array(run["answers"]).contains([["dodge", "success"], ["block", "success"]])
	assert_int(_sum(pace, "openings_spent")).is_greater(0)
	assert_int(_sum(pace, "dodges") + _sum(pace, "blocks")).is_equal(run["answers"].size())
	assert_float(_cost(pace, "body_spent")).is_greater(0.0)
	assert_float(_cost(pace, "hp_lost")).is_greater(0.0)
	assert_float(_cost(pace, "hp_healed") + _cost(pace, "heal_wasted")).is_greater(0.0)


func test_the_cost_report_is_byte_stable_with_defend_on_and_off() -> void:
	for defend: bool in [true, false]:
		var first: Dictionary = await _run("", {}, null, true, defend, true)
		var second: Dictionary = await _run("", {}, null, true, defend, true)
		assert_str(JSON.stringify(first["result"]["pace"])).is_equal(
			JSON.stringify(second["result"]["pace"])
		)


## Each floor is the sum of its fights, and its samples are theirs in order.
func test_every_floor_adds_up_to_its_fights_costs_and_samples() -> void:
	var run: Dictionary = await _run("", {}, null, true, true, true)
	var pace: Dictionary = run["result"]["pace"]

	assert_dict(pace).is_not_empty()
	var sampled := 0
	for key: String in pace:
		var samples: Array = []
		for end: Dictionary in pace[key]["ends"]:
			samples.append_array(end["plain_strikes"])
		assert_array(pace[key]["plain_strikes"]).is_equal(samples)
		sampled += samples.size()
		for field: String in _CLASH_FIELDS:
			var count := 0
			for end: Dictionary in pace[key]["ends"]:
				count += int(end[field])
			assert_int(int(pace[key][field])).is_equal(count)
		for field: String in _COST_FIELDS:
			var total := 0.0
			for end: Dictionary in pace[key]["ends"]:
				total += float(end[field])
			assert_float(float(pace[key][field])).is_equal_approx(total, 0.002)
	assert_int(sampled).is_greater(0)
	assert_int(sampled).is_less_equal(_sum(pace, "strikes_landed"))


func _cost(report: Dictionary, field: String) -> float:
	var total := 0.0
	for key: String in report:
		total += float(report[key][field])
	return total
