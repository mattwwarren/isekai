extends GdUnitTestSuite

# RFC 0018 H2 (#1085): the status strip's readout, pure. One entry per state the
# local body is in, read from replicated fields plus the owner-only view
# `StatusFeed` carries (D-SELF, D-AUTH). Exhaustion shows no number (D-NUMERIC);
# every word is a glossary word (D-PLAIN). No test here hits a model (D-LLM).

const PlainSweep = preload("res://tests/test_plain_words.gd")
const SECTION := "## The status strip"
const NAMES_HEADER := ["Key", "Say", "Begins", "Effect"]
const BEGIN_MAX_CHARS := 30
## #1171: the woozy detail (effect, cause, recovery) is 81 characters, so the pin moved off 64.
const DETAIL_MAX_CHARS := 84
const EXHAUSTION_KEYS := ["tiring", "woozy", "steeper_odds", "dark_energy", "bodily_harm"]
## The cause and the recovery every exhaustion detail ends with (#1171).
const CAUSE_AND_RECOVERY := "Failed red rolls tire you. Meditate to recover."

var _arena: Arena
var _player: PlayerActor
var _digit := RegEx.create_from_string("\\d")


func before_test() -> void:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena._floor_loaded = true
	TestSupport.set_tick(_arena, 0)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func _view(overrides := {}) -> Dictionary:
	var view := StatusFeed.empty_view()
	for key: String in overrides:
		view[key] = overrides[key]
	return view


func _keys(view := {}) -> Array:
	var keys: Array = []
	for entry: Dictionary in StatusReadout.entries(_player, _view(view)):
		keys.append(entry["key"])
	return keys


func _entry(key: String, view := {}) -> Dictionary:
	for entry: Dictionary in StatusReadout.entries(_player, _view(view)):
		if entry["key"] == key:
			return entry
	return {}


func _rider(type: String, until_turn := 3, target := "attr.con") -> Dictionary:
	return {
		StatModifiers.ENTRY_SKILL_KEY: BlowRider.RIDER_SKILL_PREFIX + type,
		StatModifiers.ENTRY_EFFECT_KEY: 0,
		StatModifiers.ENTRY_TARGET_KEY: target,
		StatModifiers.ENTRY_DELTA_KEY: -3.0,
		StatModifiers.ENTRY_UNTIL_TURN_KEY: until_turn,
	}


func _backlash(op: String, turns := 3) -> void:
	var data := {"id": "backlash:test", "op": op, "duration_turns": turns}
	if op == ContractBacklashChecks.OP_VERB_SUBSTITUTE:
		data["from"] = VerbParams.STRIKE
		data["to"] = VerbParams.DODGE
	if op == ContractBacklashChecks.OP_AIM_DRIFT:
		data["drift"] = 0.2
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	BacklashRemap.apply(_player, data, rng)


# --- Each state on and off --------------------------------------------------


func test_no_state_gives_no_entry() -> void:
	assert_array(_keys()).is_empty()


func test_each_exhaustion_checkpoint_is_its_own_entry_deepest_first() -> void:
	var component := _player.exhaustion_component
	component.current = 9.0
	assert_array(_keys()).is_empty()
	component.current = 19.0
	assert_array(_keys()).is_equal(["tiring"])
	component.current = 20.0
	assert_array(_keys()).is_equal(["woozy"])
	component.current = 40.0
	assert_array(_keys()).is_equal(["steeper_odds", "woozy"])
	component.current = 60.0
	assert_array(_keys()).is_equal(["dark_energy", "steeper_odds", "woozy"])
	component.current = 85.0
	assert_array(_keys()).is_equal(["bodily_harm", "dark_energy", "steeper_odds", "woozy"])
	component.current = 0.0
	assert_array(_keys()).is_empty()


## #1171: the early cue shows at its threshold and not below it, and gives way to woozy.
func test_the_early_cue_shows_from_its_threshold_up_to_woozy() -> void:
	var cases := [[0.0, []], [9.9, []], [10.0, ["tiring"]], [19.9, ["tiring"]], [20.0, ["woozy"]]]
	cases.append([0.0, []])
	for row: Array in cases:
		_player.exhaustion_component.current = float(row[0])
		assert_array(_keys()).override_failure_message(str(row[0])).is_equal(row[1])


func test_heat_and_chill_riders_come_and_go() -> void:
	_player.stat_modifiers = [_rider("heat")]
	assert_array(_keys()).is_equal(["rider:heat"])
	_player.stat_modifiers = [_rider("chill", 3, "attr.dex")]
	assert_array(_keys()).is_equal(["rider:chill"])
	_player.stat_modifiers = []
	assert_array(_keys()).is_empty()


## Spec only: a player never gets a shock entry today (#959).
func test_a_synthetic_shock_rider_has_an_entry() -> void:
	_player.stat_modifiers = [_rider("shock", 3, "")]
	assert_array(_keys()).is_equal(["rider:shock"])
	_player.stat_modifiers = []
	assert_array(_keys()).is_empty()


func test_a_will_break_comes_and_goes() -> void:
	_player.enter_break_state(SocialParams.FLEE_STATE, TimelineClock.BASE_INTERVAL_TICKS * 3)
	assert_array(_keys()).is_equal(["will_break"])
	TestSupport.set_tick(_arena, TimelineClock.BASE_INTERVAL_TICKS * 3)
	assert_array(_keys()).is_empty()
	TestSupport.set_tick(_arena, 0)
	_player.enter_break_state(SocialParams.FLEE_STATE, TimelineClock.BASE_INTERVAL_TICKS)
	_player._leave_break_state()
	assert_array(_keys()).is_empty()


func test_each_backlash_kind_comes_and_goes() -> void:
	for op: String in ContractBacklashChecks.BACKLASH_OPS:
		_backlash(op)
		assert_array(_keys()).is_equal(["backlash:" + op])
		BacklashRemap.clear(_player)
		assert_array(_keys()).is_empty()


func test_a_streak_comes_and_goes() -> void:
	assert_array(_keys({"streak_verb": "strike", "streak": 1})).is_equal(["streak"])
	assert_array(_keys({"streak_verb": "", "streak": 0})).is_empty()


func test_an_open_chain_comes_and_goes() -> void:
	var chains := [{"from": "dodge", "to": "strike", "turns_left": 2}]
	assert_array(_keys({"chains": chains})).is_equal(["chain"])
	assert_array(_keys({"chains": []})).is_empty()


func test_a_running_regen_comes_and_goes() -> void:
	assert_array(_keys({"regens": [{"pool": "hp", "turns_left": 3}]})).is_equal(["regen:hp"])
	assert_array(_keys({"regens": [{"pool": "will", "turns_left": 3}]})).is_equal(["regen:will"])
	assert_array(_keys({"regens": []})).is_empty()


func test_a_scar_comes_and_goes() -> void:
	_arena.run_state.scars = 1
	assert_array(_keys()).is_equal(["scar"])
	_arena.run_state.scars = 0
	assert_array(_keys()).is_empty()


# --- Names and the glossary ---------------------------------------------------


func test_every_key_has_a_name_and_the_glossary_table_matches_row_for_row() -> void:
	var rows := _glossary_rows()
	assert_int(rows.size()).override_failure_message("no status strip Names table").is_greater(0)
	var by_key := {}
	for row: Array in rows:
		by_key[str(row[0]).trim_prefix("`").trim_suffix("`")] = row
	assert_array(_sorted(by_key.keys())).is_equal(_sorted(StatusReadout.NAMES.keys()))
	for key: String in StatusReadout.NAMES:
		var names: Dictionary = StatusReadout.NAMES[key]
		assert_str(str(names["name"])).override_failure_message(key).is_not_empty()
		if not by_key.has(key):
			continue
		var row: Array = by_key[key]
		assert_str(row[1]).override_failure_message(key).is_equal(str(names["name"]))
		assert_str(row[2]).override_failure_message(key).is_equal(str(names["begin"]))
		assert_str(row[3]).override_failure_message(key).is_equal(str(names["detail"]))


func test_the_regen_names_are_the_effect_line_words() -> void:
	assert_str(str(StatusReadout.NAMES["regen:hp"]["name"])).is_equal(
		EffectsSummary.name_for(StatModifiers.HP_REGEN_TARGET)
	)
	assert_str(str(StatusReadout.NAMES["regen:will"]["name"])).is_equal(
		EffectsSummary.name_for(StatModifiers.WILL_REGEN_TARGET)
	)


func test_aura_and_convert_have_no_key_no_entry_and_no_glossary_row() -> void:
	for key: String in StatusReadout.NAMES:
		assert_bool(key.contains("aura") or key.contains("convert")).is_false()
	for row: Array in _glossary_rows():
		var key := str(row[0])
		assert_bool(key.contains("aura") or key.contains("convert")).is_false()


# --- Exhaustion shows no number -----------------------------------------------


func test_exhaustion_shows_no_number_at_any_depth() -> void:
	for step: int in range(0, 21):
		_player.exhaustion_component.current = float(step * 5)
		for entry: Dictionary in StatusReadout.entries(_player, _view()):
			if not EXHAUSTION_KEYS.has(entry["key"]):
				continue
			for text: String in [entry["name"], entry["tail"], entry["detail"], entry["begin"]]:
				assert_object(_digit.search(text)).override_failure_message(text).is_null()
				for banned: String in ["[", "]", "%", "/100"]:
					assert_str(text).not_contains(banned)
	_player.exhaustion_component.current = 100.0
	var names: Array = []
	for entry: Dictionary in StatusReadout.entries(_player, _view()):
		names.append(entry["name"])
	assert_array(names).is_equal(["Bodily harm", "Dark energy", "Steeper odds", "Woozy"])


# --- Backlash -----------------------------------------------------------------


func test_each_backlash_kind_names_itself_and_counts_turns_left() -> void:
	var seen := {}
	for op: String in ContractBacklashChecks.BACKLASH_OPS:
		_backlash(op, 3)
		var entry := _entry("backlash:" + op)
		seen[entry["name"]] = true
		assert_str(entry["tail"]).is_equal("3 turns left")
		assert_str(_entry("backlash:" + op, {"turns_taken": 2})["tail"]).is_equal("1 turn left")
		assert_dict(_entry("backlash:" + op, {"turns_taken": 3})).is_empty()
		BacklashRemap.clear(_player)
	assert_int(seen.size()).is_equal(3)


# --- Riders -------------------------------------------------------------------


func test_a_rider_counts_turns_left_and_names_its_attribute() -> void:
	_player.stat_modifiers = [_rider("heat", 3), _rider("chill", 2, "attr.dex")]
	var heat := _entry("rider:heat", {"turns_taken": 1})
	assert_str(heat["tail"]).is_equal("2 turns left")
	assert_str(heat["detail"]).contains(EffectsSummary.name_for("attr.con"))
	var chill := _entry("rider:chill", {"turns_taken": 1})
	assert_str(chill["tail"]).is_equal("1 turn left")
	assert_str(chill["detail"]).contains(EffectsSummary.name_for("attr.dex"))
	assert_str(_entry("rider:chill", {"turns_taken": 5})["tail"]).is_equal("1 turn left")
	assert_array(_keys()).is_equal(["rider:heat", "rider:chill"])


func test_a_regen_entry_is_never_read_as_a_rider() -> void:
	var regen := {
		StatModifiers.ENTRY_SKILL_KEY: "skill:regen",
		StatModifiers.ENTRY_EFFECT_KEY: 0,
		StatModifiers.ENTRY_TARGET_KEY: StatModifiers.HP_REGEN_TARGET,
		StatModifiers.ENTRY_DELTA_KEY: 5.0,
		StatModifiers.ENTRY_UNTIL_TURN_KEY: 3,
	}
	_player.stat_modifiers = [regen]
	assert_array(_keys()).is_empty()


# --- Will break ---------------------------------------------------------------


func test_a_will_break_names_its_cause_and_state_and_turns_left() -> void:
	_player.last_social_verb = VerbParams.INTIMIDATE
	_player.enter_break_state(SocialParams.FLEE_STATE, TimelineClock.BASE_INTERVAL_TICKS * 2)
	var entry := _entry("will_break")
	assert_str(entry["detail"]).contains(SocialParams.state_phrase(SocialParams.FLEE_STATE))
	assert_str(entry["detail"]).contains(SocialParams.cause_phrase("", VerbParams.INTIMIDATE))
	var turns := SocialParams.turns_left(
		_player.will_break_until_ms, Arena.now_tick_of(_player), TimelineClock.interval(_player)
	)
	assert_str(entry["tail"]).is_equal(StatusReadout.turns_left_text(turns))


# --- Streak -------------------------------------------------------------------


func test_a_streak_names_its_verb_and_count_and_the_discount() -> void:
	for n: int in [1, 2, 4, 9]:
		var entry := _entry("streak", {"streak_verb": "strike", "streak": n})
		assert_str(entry["tail"]).is_equal("strike ×%d" % n)
		var percent := roundi(VerbMomentumComponent.discount_for(n) * 100.0)
		assert_str(entry["detail"]).contains("%d%%" % percent)
		assert_int(entry["turns"]).is_equal(0)
	var capped := _entry("streak", {"streak_verb": "strike", "streak": 9})
	assert_str(capped["detail"]).contains("%d%%" % roundi(VerbMomentumComponent.CAP * 100.0))


# --- Open chain (R2) ----------------------------------------------------------


func test_an_open_chain_shows_turns_left_and_names_both_verbs() -> void:
	var entry := _entry("chain", {"chains": [{"from": "dodge", "to": "strike", "turns_left": 2}]})
	assert_str(entry["id"]).is_equal("chain:strike")
	assert_str(entry["name"]).is_equal("Chain open")
	assert_str(entry["tail"]).is_equal("2 turns left")
	assert_str(entry["detail"]).contains("dodge")
	assert_str(entry["detail"]).contains("strike")
	var one := _entry("chain", {"chains": [{"from": "dodge", "to": "strike", "turns_left": 1}]})
	assert_str(one["tail"]).is_equal("1 turn left")
	var three := _entry("chain", {"chains": [{"from": "dodge", "to": "strike", "turns_left": 3}]})
	assert_str(three["tail"]).is_equal("3 turns left")


func test_two_chains_to_different_verbs_give_two_entries() -> void:
	var chains := [
		{"from": "dodge", "to": "strike", "turns_left": 2},
		{"from": "parry", "to": "block", "turns_left": 1},
	]
	var ids: Array = []
	for entry: Dictionary in StatusReadout.entries(_player, _view({"chains": chains})):
		ids.append(entry["id"])
	assert_array(ids).is_equal(["chain:strike", "chain:block"])


# --- The opening (RFC 0020 B4) ------------------------------------------------


func test_an_opening_shows_its_turns_left_and_what_to_do_with_it() -> void:
	assert_array(_keys({"openings": []})).is_empty()
	assert_array(_keys({"openings": [{"actor_id": "enemy:a", "turns_left": 0}]})).is_empty()
	var entry := _entry("opening", {"openings": [{"actor_id": "enemy:a", "turns_left": 2}]})
	assert_str(entry["id"]).is_equal("opening")
	assert_str(StatusReadout.row_text(entry)).is_equal("Opening, 2 turns left")
	assert_int(entry["turns"]).is_equal(2)
	assert_str(entry["begin"]).is_equal("Opening: strike back")
	assert_str(entry["detail"]).contains("cannot be dodged, blocked or countered")


## However many attackers are open, it is one entry, and it lasts as long as the
## longest of them.
func test_two_openings_give_one_entry_with_the_longest_turns() -> void:
	for turns: Array in [[1, 2], [2, 1]]:
		var openings := [
			{"actor_id": "enemy:a", "turns_left": turns[0]},
			{"actor_id": "enemy:b", "turns_left": turns[1]},
		]
		assert_array(_keys({"openings": openings})).is_equal(["opening"])
		assert_int(_entry("opening", {"openings": openings})["turns"]).is_equal(2)


## Off the real component, through the view the owner's strip reads.
func test_the_opening_entry_goes_when_it_is_spent_and_when_it_lapses() -> void:
	var enemy := TestSupport.add_enemy_to_arena(_arena, "enemy:open", Vector2(40.0, 0.0))
	enemy.set_physics_process(false)
	var openings := _player.opening_component
	openings.record(enemy)
	assert_array(_live_rows()).is_equal(["Opening, 2 turns left"])
	assert_bool(openings.spend(enemy)).is_true()
	assert_array(_live_rows()).is_empty()

	openings.record(enemy)
	var clock := TimelineClock.new()
	clock.advance(_player)
	assert_array(_live_rows()).is_equal(["Opening, 1 turn left"])
	clock.advance(_player)
	assert_array(_live_rows()).is_empty()


## What a body suffers comes first, what it can use after.
func test_the_opening_sits_after_the_riders_and_before_the_streak() -> void:
	_player.stat_modifiers = [_rider("heat")]
	var view := {
		"streak_verb": "strike",
		"streak": 2,
		"openings": [{"actor_id": "enemy:a", "turns_left": 2}],
	}
	assert_array(_keys(view)).is_equal(["rider:heat", "opening", "streak"])


# --- Running regen (R2) -------------------------------------------------------


func test_a_running_regen_shows_turns_left_and_its_pool_hue() -> void:
	var hp := _entry("regen:hp", {"regens": [{"pool": "hp", "turns_left": 3}]})
	assert_str(hp["id"]).is_equal("regen:hp")
	assert_str(hp["name"]).is_equal("HP regeneration")
	assert_str(hp["tail"]).is_equal("3 turns left")
	TestSupport.assert_color(self, hp["hue"], UITokens.POOL_HP, "hp regen hue")
	TestSupport.assert_color(self, hp["hue"], PoolReadout.hue(&"hp"), "hp regen hue")
	var will := _entry("regen:will", {"regens": [{"pool": "will", "turns_left": 2}]})
	assert_str(will["name"]).is_equal("will regeneration")
	TestSupport.assert_color(self, will["hue"], UITokens.POOL_WILL, "will regen hue")
	var gone := _keys({"regens": [{"pool": "hp", "turns_left": 0}]})
	assert_array(gone).is_empty()
	_arena.run_state.scars = 1
	TestSupport.assert_color(self, _entry("scar")["hue"], UITokens.INK, "other rows are ink")


# --- Order and cap ------------------------------------------------------------


func test_entries_are_ordered_and_capped_with_more() -> void:
	_player.enter_break_state(SocialParams.FLEE_STATE, TimelineClock.BASE_INTERVAL_TICKS * 3)
	_backlash(ContractBacklashChecks.OP_AIM_DRIFT)
	_player.exhaustion_component.current = 20.0
	_player.stat_modifiers = [_rider("heat")]
	_arena.run_state.scars = 1
	var view := {
		"streak_verb": "strike",
		"streak": 2,
		"chains": [{"from": "dodge", "to": "strike", "turns_left": 2}],
		"regens": [{"pool": "hp", "turns_left": 3}],
	}
	(
		assert_array(_keys(view))
		. is_equal(
			[
				"will_break",
				"backlash:aim_drift",
				"woozy",
				"rider:heat",
				"streak",
				"chain",
				"regen:hp",
				"scar",
			]
		)
	)
	var entries := StatusReadout.entries(_player, _view(view))
	assert_int(StatusReadout.shown(entries).size()).is_equal(UITokens.STATUS_MAX_ENTRIES)
	assert_str(StatusReadout.more_text(entries.size() - UITokens.STATUS_MAX_ENTRIES)).is_equal(
		"+4 more"
	)
	assert_int(StatusReadout.shown(entries.slice(0, 3)).size()).is_equal(3)
	assert_str(StatusReadout.more_text(0)).is_empty()


# --- Turns, urgent order, fit and the summary (R-FIT, R7, R8) -----------------


func test_a_timed_entry_carries_its_turns_and_an_open_ended_one_carries_none() -> void:
	_player.enter_break_state(SocialParams.FLEE_STATE, TimelineClock.BASE_INTERVAL_TICKS * 3)
	_player.stat_modifiers = [_rider("heat", 5)]
	_player.exhaustion_component.current = 20.0
	var view := {
		"turns_taken": 2,
		"streak_verb": "strike",
		"streak": 2,
		"chains": [{"from": "dodge", "to": "strike", "turns_left": 3}],
		"regens": [{"pool": "will", "turns_left": 4}],
	}
	assert_int(_entry("rider:heat", view)["turns"]).is_equal(3)
	assert_int(_entry("chain", view)["turns"]).is_equal(3)
	assert_int(_entry("regen:will", view)["turns"]).is_equal(4)
	assert_int(_entry("will_break", view)["turns"]).is_greater(0)
	assert_int(_entry("streak", view)["turns"]).is_equal(0)
	assert_int(_entry("woozy", view)["turns"]).is_equal(0)


func _fake(id: String, turns: int) -> Dictionary:
	return {"id": id, "name": id, "turns": turns}


func test_urgent_puts_the_fewest_turns_first_then_the_newest() -> void:
	var entries: Array = [
		_fake("streak", 0),
		_fake("woozy", 0),
		_fake("chain", 3),
		_fake("heat", 1),
	]
	var seen := {"streak": 1, "woozy": 2, "chain": 3, "heat": 4}
	var before := entries.duplicate()
	var ids: Array = []
	for entry: Dictionary in StatusReadout.urgent(entries, seen):
		ids.append(entry["id"])
	assert_array(ids).is_equal(["heat", "chain", "woozy", "streak"])
	assert_array(entries).is_equal(before)
	# Timed ties go to the newest, and an id the strip never saw counts as oldest.
	var ties: Array = [_fake("a", 2), _fake("b", 2), _fake("unseen", 2)]
	var tie_ids: Array = []
	for entry: Dictionary in StatusReadout.urgent(ties, {"a": 5, "b": 9}):
		tie_ids.append(entry["id"])
	assert_array(tie_ids).is_equal(["b", "a", "unseen"])


func test_fit_is_full_at_the_token_and_compact_below_it() -> void:
	var cases := [
		# count, room, compact, summary, shown, hidden
		[0, 372.0, false, false, 0, 0],
		[0, 10.0, false, false, 0, 0],
		[10, 372.0, false, false, 4, 6],
		[10, 264.0, false, false, 4, 6],
		[3, 372.0, false, false, 3, 0],
		[6, 114.0, true, false, 3, 3],
		[4, 114.0, true, false, 4, 0],
		[3, 114.0, true, false, 3, 0],
		[6, 84.0, true, false, 2, 4],
		[3, 84.0, true, false, 3, 0],
		[4, 84.0, true, false, 2, 2],
		[6, 56.0, true, false, 1, 5],
		[2, 56.0, true, false, 2, 0],
		[6, 55.9, true, true, 0, 6],
		[6, 50.0, true, true, 0, 6],
		[2, 27.9, true, true, 0, 2],
		[1, 50.0, true, false, 1, 0],
		[1, 27.9, true, true, 0, 1],
		[6, 82.0, true, false, 1, 5],
		[6, UITokens.STATUS_STRIP_MAX_HEIGHT, false, false, 4, 2],
		[6, UITokens.STATUS_STRIP_MAX_HEIGHT - 0.1, true, false, 4, 2],
	]
	for case: Array in cases:
		var result := StatusReadout.fit(case[0], case[1])
		var label := "fit(%d, %s)" % [case[0], case[1]]
		assert_bool(result["compact"]).override_failure_message(label).is_equal(case[2])
		assert_bool(result["summary"]).override_failure_message(label).is_equal(case[3])
		assert_int(result["shown"]).override_failure_message(label).is_equal(case[4])
		assert_int(result["hidden"]).override_failure_message(label).is_equal(case[5])
		assert_int(result["shown"]).is_less_equal(UITokens.STATUS_MAX_ENTRIES)


func test_slot_lines_is_the_caption_lines_the_room_holds() -> void:
	assert_int(StatusReadout.slot_lines(56.0)).is_equal(3)
	assert_int(StatusReadout.slot_lines(84.0)).is_equal(5)
	assert_int(StatusReadout.slot_lines(0.0)).is_equal(1)


func test_the_summary_reads_the_top_name_and_falls_back_to_a_count() -> void:
	var ordered: Array = [{"name": "Heat"}, {"name": "Woozy"}]
	assert_str(StatusReadout.summary_text(ordered, 6)).is_equal("Heat, +5 more")
	assert_str(StatusReadout.summary_text([ordered[0]], 1)).is_equal("Heat")
	var long: Array = [{"name": "x".repeat(40)}]
	assert_str(StatusReadout.summary_text(long, 6)).is_equal("6 states")
	assert_str(StatusReadout.states_text(1)).is_equal("1 state")
	assert_str(StatusReadout.list_header(7)).is_equal("7 states")
	# Every real name, with the longest verb, fits the summary budget.
	var worst := "%s, +9 more"
	for key: String in StatusReadout.NAMES:
		var text := worst % StatusReadout.NAMES[key]["name"]
		assert_int(text.length()).override_failure_message(text).is_less_equal(
			UITokens.STATUS_SUMMARY_MAX_CHARS
		)


# --- Callout diff -------------------------------------------------------------


func test_callouts_are_silent_at_baseline_and_announce_begins_and_resets() -> void:
	var one := StatusReadout.entries(_player, _view({"streak_verb": "strike", "streak": 1}))
	assert_array(StatusReadout.callouts(null, one)).is_empty()
	var none := StatusReadout.entries(_player, _view())
	assert_array(StatusReadout.callouts(_ids(none), one)).is_equal(
		[StatusReadout.NAMES["streak"]["begin"] % "strike"]
	)
	assert_array(StatusReadout.callouts(_ids(one), none)).is_equal(["Streak ended: strike"])
	var two := StatusReadout.entries(_player, _view({"streak_verb": "strike", "streak": 2}))
	assert_array(StatusReadout.callouts(_ids(one), two)).is_empty()
	var dodge := StatusReadout.entries(_player, _view({"streak_verb": "dodge", "streak": 1}))
	assert_array(StatusReadout.callouts(_ids(two), dodge)).is_equal(
		["Streak ended: strike", StatusReadout.NAMES["streak"]["begin"] % "dodge"]
	)


func test_a_count_down_is_no_callout_and_a_chain_or_regen_begin_is_one() -> void:
	var three := StatusReadout.entries(
		_player, _view({"regens": [{"pool": "hp", "turns_left": 3}]})
	)
	var two := StatusReadout.entries(_player, _view({"regens": [{"pool": "hp", "turns_left": 2}]}))
	assert_array(StatusReadout.callouts(_ids(three), two)).is_empty()
	assert_array(StatusReadout.callouts([], two)).is_equal(
		[StatusReadout.NAMES["regen:hp"]["begin"]]
	)
	var chain := StatusReadout.entries(
		_player, _view({"chains": [{"from": "dodge", "to": "strike", "turns_left": 2}]})
	)
	assert_array(StatusReadout.callouts([], chain)).is_equal(
		[StatusReadout.NAMES["chain"]["begin"] % "strike"]
	)


## R2 (#1171): a callout fires only on an upward move. Meditating from woozy back to
## tiring (25 to 15) updates the entry silently; a later rise still calls out.
func test_a_fall_back_into_tiring_is_silent_and_a_rise_still_calls_out() -> void:
	var component := _player.exhaustion_component
	component.current = 25.0
	var at25 := StatusReadout.entries(_player, _view())
	component.current = 15.0
	var at15 := StatusReadout.entries(_player, _view())
	component.current = 85.0
	var at85 := StatusReadout.entries(_player, _view())
	assert_array(_ids(at25)).is_equal(["woozy"])
	assert_array(_ids(at15)).is_equal(["tiring"])
	assert_array(StatusReadout.callouts(_ids(at25), at15)).is_empty()
	assert_array(StatusReadout.callouts(_ids(at15), at25)).is_equal(["Woozy: failed red roll"])
	assert_array(StatusReadout.callouts(_ids(at85), at15)).is_empty()
	assert_array(StatusReadout.callouts([], at15)).is_equal(["Tiring: failed red roll"])


# --- Exhaustion names its cause (#1171) ----------------------------------------


func test_every_exhaustion_begin_names_the_failed_red_roll() -> void:
	for key: String in EXHAUSTION_KEYS:
		var names: Dictionary = StatusReadout.NAMES[key]
		assert_str(names["begin"]).is_equal("%s: failed red roll" % names["name"])


## A checkpoint detail reads effect, then cause, then recovery; Tiring's is the
## cause and the recovery alone.
func test_every_exhaustion_detail_ends_with_the_cause_and_the_recovery() -> void:
	for key: String in EXHAUSTION_KEYS:
		var detail := str(StatusReadout.NAMES[key]["detail"])
		assert_str(detail).override_failure_message(detail).ends_with(CAUSE_AND_RECOVERY)
		var effect := detail.trim_suffix(CAUSE_AND_RECOVERY).strip_edges()
		if key == StatusReadout.TIRING_KEY:
			assert_str(effect).is_empty()
		else:
			assert_str(effect).override_failure_message(key).is_not_empty()
			assert_str(effect).ends_with(".")


# --- Plain words and width ----------------------------------------------------


func test_every_string_is_plain_names_no_agent_and_fits_its_width() -> void:
	var retired := PlainSweep.retired_entries()
	var longest := _longest_slot()
	for key: String in StatusReadout.NAMES:
		var names: Dictionary = StatusReadout.NAMES[key]
		for field: String in ["name", "begin", "detail"]:
			var text := _filled(str(names[field]), longest)
			_assert_plain(text, retired)
		var begin := _filled(str(names["begin"]), longest)
		assert_int(begin.length()).override_failure_message(begin).is_less_equal(BEGIN_MAX_CHARS)
		var detail := _filled(str(names["detail"]), longest)
		assert_int(detail.length()).override_failure_message(detail).is_less_equal(DETAIL_MAX_CHARS)
	_assert_plain(StatusReadout.more_text(9), retired)
	_assert_plain(StatusReadout.STREAK_ENDED % longest, retired)
	assert_int((StatusReadout.STREAK_ENDED % longest).length()).is_less_equal(BEGIN_MAX_CHARS)
	for state: String in [
		SocialParams.YIELD_STATE,
		SocialParams.FLEE_STATE,
		SocialParams.BETRAY_STATE,
		SocialParams.FOLLOW_STATE,
	]:
		_player.last_social_verb = VerbParams.INTIMIDATE
		_player.enter_break_state(state, TimelineClock.BASE_INTERVAL_TICKS)
		var detail: String = _entry("will_break")["detail"]
		_assert_plain(detail, retired)
		assert_int(detail.length()).override_failure_message(detail).is_less_equal(DETAIL_MAX_CHARS)


# --- Helpers ------------------------------------------------------------------


func _ids(entries: Array) -> Array:
	var ids: Array = []
	for entry: Dictionary in entries:
		ids.append(entry["id"])
	return ids


## The strip lines of the player's own live view.
func _live_rows() -> Array:
	return StatusReadout.entries(_player, StatusFeed.view_of(_player)).map(StatusReadout.row_text)


func _glossary_rows() -> Array:
	var section := PlainSweep.section_text(PlainSweep.glossary_source(), SECTION)
	for table: Dictionary in PlainSweep.glossary_tables(section):
		var cells: Array = table["header"]
		if cells.size() >= NAMES_HEADER.size() and cells.slice(0, 4) == NAMES_HEADER:
			return table["rows"]
	return []


func _sorted(values: Array) -> Array:
	var copy := values.duplicate()
	copy.sort()
	return copy


## The longest word a `%s` slot can hold: a verb id or an attribute name.
func _longest_slot() -> String:
	var longest := ""
	for word: String in VerbParams.VERB_IDS + [EffectsSummary.name_for("attr.con")]:
		if word.length() > longest.length():
			longest = word
	return longest


func _filled(template: String, word: String) -> String:
	return template.replace("%s", word).replace("%d", "100").replace("%%", "%")


func _assert_plain(text: String, retired: Array) -> void:
	(
		assert_array(PlainSweep.retired_hits(text, retired))
		. override_failure_message("retired word in: %s" % text)
		. is_empty()
	)
	for agent: String in ["oracle", "chorus", "the model"]:
		assert_str(text.to_lower()).override_failure_message(text).not_contains(agent)
