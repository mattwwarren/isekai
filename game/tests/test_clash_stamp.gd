extends GdUnitTestSuite

## The clash on the striker's Event, and a shocked body that does not react (RFC
## 0020 B5; D-CLASHFIELDS and D-ELEMENT are that RFC's proposals). The draw is
## never stubbed: `ClashSupport.seed_for` finds a stream that draws what a case needs.

const REPLAY := "res://tests/fixtures/clash_replay_before_b5.json"
const REPLAY_ROUNDS := 12
## The round of the replay in which the player dodges first and so earns an opening.
const REPLAY_DODGE_ROUND := 5
const MET_BY := ContractConditionChecks.EVENT_CTX_MET_BY_FIELD
const PRESSURE := ContractConditionChecks.EVENT_CTX_PRESSURE_FIELD
const OPENING := ContractConditionChecks.EVENT_CTX_OPENING_FIELD
const SHOCK := BlowRider.SHOCK_DAMAGE_TYPE
const DELAY := BlowRider.DELAY_BASE_TICKS

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	SkillLedger.clear()
	_stand_up()


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


# --- The stamp ------------------------------------------------------------------


func test_met_by_names_each_drawn_reaction_and_none() -> void:
	for drawn: String in Clash.REACTIONS + [Clash.NONE]:
		_stand_up()
		var event := _strike_drawing(drawn)
		assert_str(str(event["ctx"].get(MET_BY))).is_equal(drawn)
		assert_bool(event["ctx"].has(OPENING)).override_failure_message(drawn).is_false()
		_assert_valid(event)


## Two bodies press the striker, so the figure is not the countering body's alone.
func test_pressure_rides_only_with_a_counter() -> void:
	for drawn: String in Clash.REACTIONS + [Clash.NONE]:
		_stand_up()
		_second_hostile()
		var expected := Clash.pressure(_player, _enemy)
		assert_float(expected).is_equal_approx(1.0, 0.0001)
		var ctx: Dictionary = _strike_drawing(drawn)["ctx"]
		if drawn == Clash.COUNTER:
			assert_float(ctx.get(PRESSURE, -1.0)).is_equal(expected)
		else:
			assert_bool(ctx.has(PRESSURE)).override_failure_message(drawn).is_false()


func test_the_reacting_bodys_own_event_carries_no_clash_field() -> void:
	for reaction: String in Clash.REACTIONS:
		_stand_up()
		_strike_drawing(reaction)
		var reactions := ClashSupport.reaction_events(_enemy)
		assert_array(reactions).has_size(1)
		assert_dict(_stamps(reactions[0])).override_failure_message(reaction).is_empty()


func test_a_spent_opening_is_stamped_once() -> void:
	Clash.note_chosen_dodge(_enemy, _player)
	var opened := _strike_drawing(Clash.DODGE)
	assert_str(opened["outcome"]).is_equal("success")
	assert_dict(_stamps(opened)).is_equal({MET_BY: Clash.NONE, OPENING: true})
	_assert_valid(opened)

	assert_dict(_stamps(_strike_drawing(Clash.DODGE))).is_equal({MET_BY: Clash.DODGE})


func test_an_opening_spent_on_a_staggered_body_is_stamped() -> void:
	Clash.note_chosen_block(_enemy, _player)
	_enemy.stagger(700)
	var event := _strike_drawing(Clash.DODGE)
	assert_dict(_stamps(event)).is_equal({MET_BY: Clash.NONE, OPENING: true})


## The outcome shows which of these reached the body. Nothing was drawn for in any.
func test_a_strike_nothing_was_drawn_for_carries_no_clash_field() -> void:
	var cases := {
		"clash off": ["success", func() -> void: _arena.clash_enabled = false],
		"staggered": ["success", func() -> void: _enemy.stagger(700)],
		"broken": ["success", func() -> void: _enemy.enter_break_state("yield", 1000)],
		"unaware": ["success", func() -> void: _enemy.enemy_params.aggro_range = 1.0],
		"spent": ["success", func() -> void: _enemy.reacted_at_turn = _enemy.turn_count],
		"cannot pay": ["success", func() -> void: _enemy.body_component.current = 0.0],
		"i-frames": ["fail", func() -> void: _enemy.open_iframes()],
		"height": ["fail", func() -> void: _enemy.height_layer = HeightLayer.AIRBORNE],
		"refused": ["fail", func() -> void: _player.stagger(700)],
	}
	for label: String in cases:
		_stand_up()
		assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
		(cases[label][1] as Callable).call()
		var event := ClashSupport.strike(_player, _enemy)
		assert_str(event["outcome"]).override_failure_message(label).is_equal(cases[label][0])
		assert_dict(_stamps(event)).override_failure_message(label).is_empty()


func test_a_strike_on_a_player_and_another_verb_carry_no_clash_field() -> void:
	assert_dict(_stamps(ClashSupport.strike(_enemy, _player))).is_empty()
	_strike_drawing(Clash.NONE)
	for verb: String in ["observe", "dodge"]:
		var event := _player.verb_controller.resolve(verb, {"target": _enemy})
		assert_str(event["outcome"]).is_equal("success")
		assert_dict(_stamps(event)).override_failure_message(verb).is_empty()


# --- The shock ------------------------------------------------------------------


func test_a_shocked_hostile_does_not_react() -> void:
	BlowRider.attach(_enemy, SHOCK, 1.0)
	assert_bool(_enemy.is_shocked()).is_true()
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	ClashSupport.assert_no_reaction(self, _player, _enemy)

	var event := ClashSupport.strike(_player, _enemy)
	assert_str(event["outcome"]).is_equal("success")
	assert_dict(_stamps(event)).is_empty()


func test_the_shock_ends_when_the_clock_reaches_the_delayed_action() -> void:
	BlowRider.attach(_enemy, SHOCK, 1.0)
	assert_int(_enemy.shocked_until_tick).is_equal(DELAY)
	TestSupport.set_tick(_arena, DELAY - 1)
	assert_bool(_enemy.is_shocked()).is_true()
	TestSupport.set_tick(_arena, DELAY)
	assert_bool(_enemy.is_shocked()).is_false()


func test_a_hostile_reacts_again_after_its_delayed_action() -> void:
	BlowRider.attach(_enemy, SHOCK, 1.0)
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, Clash.DODGE)).is_true()
	ClashSupport.assert_no_reaction(self, _player, _enemy)

	_arena.turn_controller._commit_action(_enemy)
	assert_int(_arena.turn_controller.current_tick).is_equal(_enemy.shocked_until_tick)
	assert_str(Clash.react(_player, _enemy)).is_equal(Clash.DODGE)


func test_only_a_hostile_given_a_delay_is_shocked() -> void:
	var npc := TestSupport.add_npc_to_arena(_arena, "npc:near", Vector2(0.0, 40.0))
	for body: Actor in [_player, npc]:
		BlowRider.attach(body, SHOCK, 1.0)
		assert_bool(body.is_shocked()).override_failure_message(body.actor_id).is_false()
	BlowRider.attach(_enemy, SHOCK, 0.0)
	assert_bool(_enemy.is_shocked()).is_false()


## Joining is not a reaction, so a shocked body still weighs on a counter.
func test_a_shocked_hostile_still_adds_pressure() -> void:
	var second := _second_hostile()
	var before := Clash.pressure(_player, second)
	BlowRider.attach(_enemy, SHOCK, 1.0)
	assert_bool(_enemy.is_shocked()).is_true()
	assert_float(Clash.pressure(_player, second)).is_equal(before)
	assert_float(before).is_equal_approx(1.0, 0.0001)


# --- The shock on the turn clock ------------------------------------------------


## Against a faster player the hostile is not due in the beat the shock lands in, so
## it stays undrawn for each strike until its pushed-back action lands.
func test_a_shocked_hostile_stays_undrawn_until_its_pushed_action_lands() -> void:
	_player.speed = 2.0
	var start := _begin_primed_battle(TimelineClock.interval(_player))
	var turns := _arena.turn_controller
	assert_int(turns.pending_attack_count(_player)).is_equal(0)
	_strike_with_shock()
	var due := start + TimelineClock.interval(_player) + DELAY
	assert_int(_enemy.next_at).is_equal(due)

	for beat: int in 2:
		var label := "beat %d" % beat
		assert_int(turns.current_tick).override_failure_message(label).is_less(due)
		var event := _next_strike(Clash.DODGE)
		assert_str(event["outcome"]).override_failure_message(label).is_equal("success")
		assert_dict(_stamps(event)).override_failure_message(label).is_empty()

	assert_int(turns.current_tick).is_equal(due)
	assert_int(_enemy.turns_taken).is_equal(1)
	assert_dict(_stamps(_next_strike(Clash.DODGE))).is_equal({MET_BY: Clash.DODGE})


## The limit of a strike's shock: the attack already telegraphed lands inside the
## same player action, at the pushed tick, and ends it.
func test_a_strike_shock_on_a_telegraphing_hostile_is_over_by_the_next_strike() -> void:
	var start := _begin_primed_battle(0)
	var turns := _arena.turn_controller
	assert_int(turns.pending_attack_count(_player)).is_equal(1)
	_strike_with_shock()
	assert_int(turns.current_tick).is_equal(start + DELAY)
	assert_int(_enemy.shocked_until_tick).is_equal(start + DELAY)
	assert_bool(_enemy.is_shocked()).is_false()
	assert_int(_enemy.next_at).is_equal(start + DELAY + TimelineClock.interval(_enemy))

	var event := _next_strike(Clash.DODGE)
	assert_str(event["outcome"]).is_equal("fail")
	assert_dict(_stamps(event)).is_equal({MET_BY: Clash.DODGE})
	var reactions := ClashSupport.reaction_events(_enemy)
	assert_array(reactions).has_size(1)
	assert_str(reactions[0]["verb"]).is_equal("dodge")


## A hazard ticks after the beat has moved the clock, so its shock is still in force
## when the player strikes next.
func test_a_hazard_shock_still_holds_at_the_next_strike() -> void:
	var cell := FloorOverlay.cell_of(_enemy.global_position)
	assert_bool(cell == FloorOverlay.cell_of(_player.global_position)).is_false()
	var overlay := _arena.floor_overlay
	assert_int(overlay.write_cells([cell], SHOCK, 100, FloorOverlay.NO_EXPIRY)).is_equal(1)
	var turns := _arena.turn_controller
	turns.enabled = true
	turns.begin_battle(_player)
	_player.verb_controller.resolve("observe", {"target": _enemy})
	assert_bool(_enemy.is_shocked()).is_true()
	assert_int(_enemy.next_at).is_equal(_enemy.shocked_until_tick)
	assert_int(_enemy.shocked_until_tick).is_greater(turns.current_tick)
	assert_int(turns.pending_attack_count(_player)).is_equal(1)

	var event := _next_strike(Clash.DODGE)
	assert_str(event["outcome"]).is_equal("success")
	assert_dict(_stamps(event)).is_empty()
	assert_array(ClashSupport.reaction_events(_enemy)).is_empty()


# --- The replay -----------------------------------------------------------------


## A fight recorded before the clash was stamped, with no shock in it, plays out the
## same apart from the three fields.
func test_a_run_recorded_before_the_stamp_is_unchanged_apart_from_it() -> void:
	var recorded: Dictionary = ContractLoader.read_json(REPLAY)
	var played: Dictionary = JSON.parse_string(
		JSON.stringify(_replay(int(recorded["run_seed"])), "", true, true)
	)
	var met := {}
	var openings := 0
	for event: Dictionary in played["events"]:
		var stamps := _stamps(event)
		if stamps.has(MET_BY):
			met[stamps[MET_BY]] = true
		openings += int(stamps.has(OPENING))
		for field: String in stamps:
			event["ctx"].erase(field)
	assert_array(met.keys()).contains_exactly_in_any_order(Clash.REACTIONS + [Clash.NONE])
	assert_int(openings).is_equal(1)

	assert_array(played["bodies"]).is_equal(recorded["bodies"])
	assert_int(played["events"].size()).is_equal(recorded["events"].size())
	for index: int in recorded["events"].size():
		assert_dict(played["events"][index]).override_failure_message("event %d" % index).is_equal(
			recorded["events"][index]
		)


# --- Helpers --------------------------------------------------------------------


func _stand_up() -> void:
	var fight := ClashSupport.stand_up(self, _arena, true)
	_arena = fight["arena"]
	_player = fight["player"]
	_enemy = fight["enemy"]


func _second_hostile() -> EnemySquare:
	var second := TestSupport.add_enemy_to_arena(_arena, "enemy:second", Vector2(0.0, 40.0))
	second.set_physics_process(false)
	return second


## The player's strike on the hostile, on a run seed whose next draw is `wanted`.
func _strike_drawing(wanted: String) -> Dictionary:
	assert_bool(ClashSupport.seed_for(_arena, _player, _enemy, wanted)).is_true()
	return ClashSupport.strike(_player, _enemy)


## The clash fields `event` carries.
func _stamps(event: Dictionary) -> Dictionary:
	var found := {}
	for field: String in [MET_BY, PRESSURE, OPENING]:
		if event["ctx"].has(field):
			found[field] = event["ctx"][field]
	return found


func _assert_valid(event: Dictionary) -> void:
	assert_array(ContractLoader.validate("event", event)).is_empty()


## A turn-clock battle whose player holds a primed shock strike, primed off the clock
## so the dodges spend none of its beats. The hostile's first action is due `lead`
## ticks after the player's. Returns the tick the battle starts at.
func _begin_primed_battle(lead: int) -> int:
	var effects := [EffectSupport.strike_effect(SHOCK)]
	assert_bool(TestSupport.grant_to(_player, effects, "skill:typed")).is_true()
	TestSupport.prime_dodge_burst(_player)
	var start := _player.next_at
	TestSupport.set_tick(_arena, start)
	_enemy.next_at = start + lead
	_arena.turn_controller.enabled = true
	_arena.turn_controller.begin_battle(_player)
	return start


## The blow that lands the shock is itself drawn for: the shock follows the draw. It
## reads the primed dodges from the sink, so nothing is cleared before it.
func _strike_with_shock() -> void:
	_refresh()
	var event := _strike_drawing(Clash.NONE)
	assert_str(str(event.get(ContractVocabulary.DAMAGE_TYPE_FIELD))).is_equal(SHOCK)
	assert_str(event["outcome"]).is_equal("success")
	assert_dict(_stamps(event)).is_equal({MET_BY: Clash.NONE})


## The player's next decision, a plain strike: clearing the sink unprimes the shock.
func _next_strike(wanted: String) -> Dictionary:
	EventSink.clear()
	_refresh()
	return _strike_drawing(wanted)


## Leaves nothing but the draw to decide the next strike.
func _refresh() -> void:
	_player.cooldowns.clear()
	_refill()


func _refill() -> void:
	for body: Actor in [_player, _enemy]:
		body.body_component.reset()
		body.mana_component.reset()


## The script `REPLAY` was recorded with: changing it orphans the recording.
func _replay(run_seed: int) -> Dictionary:
	_stand_up()
	_arena.run_state.run_seed = run_seed
	var bodies: Array = []
	for index: int in REPLAY_ROUNDS:
		_refill()
		if index == REPLAY_DODGE_ROUND:
			_player.verb_controller.resolve("dodge", {})
			ClashSupport.strike(_enemy, _player)
			ClashSupport.strike(_player, _enemy)
		else:
			ClashSupport.strike(_player, _enemy)
			ClashSupport.strike(_enemy, _player)
		var row: Array = []
		for body: Actor in [_player, _enemy]:
			row.append_array([body.hp, body.body_component.current])
		bodies.append(row)
	var events := EventSink.events().map(
		func(event: Dictionary) -> Dictionary:
			var kept := event.duplicate(true)
			kept.erase(ContractVocabulary.EVENT_ID_FIELD)
			return kept
	)
	return {"events": events, "bodies": bodies}
