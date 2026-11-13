extends GdUnitTestSuite

# Timed `attr.*` and `resource.*` effects (RFC 0012 B6). A fired skill's
# `{"turns": n}` effect on an attribute or a resource maximum is a timed
# modifier on the body (`Actor.stat_modifiers`): the attribute reads its stored
# base plus the delta through `ActorAttributes.effective`, the maximum moves by a
# recorded delta, and both come back exactly once the body has taken n of its
# own turns (`TimelineClock.advance`; D-TICKS in ARCHITECTURE.md).
# Everything runs on the authority inside
# `VerbController.resolve` (D-AUTH), so these drive `resolve` directly.
#
# These bodies are bare: no `Arena`, so no clock advances them and the cases
# call `TimelineClock.new().advance` by hand. In a live arena the first advance
# happens inside the firing decision itself (`verb_controller.gd` applies the
# modifier, then `TurnBasedCombat._commit_action` advances the clock for that
# same decision), so the sequence is fire, advance 1, advance 2, advance 3
# expires, exactly as here.
#
# The trigger is `dodge_burst`, primed by three dodges before the skill is
# granted (A3: the window is already-submitted history). Every skill-building
# helper is private to this suite on purpose: `test_support.gd` is at its
# line ceiling.

const PLAYER_ID := "player:mods"
const EPSILON := 0.0001
## Off neutral on every key, so no case passes by reading the default.
const BASE := {"dex": 41.5, "str": 33.0, "wis": 28.25, "cha": 52.0, "con": 19.75, "lck": 6.0}
const POOL := 100.0
## The keys a stored entry may carry (RFC 0012 proposal D-SAME: none is a peer).
const ENTRY_KEYS := ["skill", "effect", "target", "delta", "until_turn"]
## The key list and order of an untyped Event: a modifier adds no Event key.
const EVENT_KEYS := [
	"id",
	"t_ticks",
	"actor_turn",
	"actor",
	"verb",
	"outcome",
	"target",
	"observers",
	"skills_fired",
	"ctx",
]
## `test_play_driver_differential.gd`'s schedule and gap, copied rather than
## shared: no shared extraction in this ticket.
const SCHEDULE := ["dodge", "dodge", "dodge", "strike"]
const STRIKE_GAP_PX := 100.0
const RANGE_WIDENING_PX := 100.0

var _player: PlayerActor
var _opponent: EnemySquare
var _clock: TimelineClock
var _replay_players: Dictionary = {}


## The opponent puts the caster in combat, as `test_effect_interpreter.gd`'s does.
func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_player = auto_free(TestSupport.make_player(PLAYER_ID))
	add_child(_player)
	_opponent = auto_free(TestSupport.make_enemy("enemy:mods"))
	add_child(_opponent)
	_player.global_position = Vector2.ZERO
	_opponent.global_position = Vector2(40.0, 0.0)
	_player.attributes = BASE.duplicate()
	_clock = TimelineClock.new()
	_replay_players = {}


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


# --- acceptance 1: a timed attribute and a timed maximum -----------------------


func test_attr_str_minus_three_for_three_turns_restores_exactly_on_the_third_own_turn() -> void:
	_prime_and_grant([_timed("attr.str", "add", -3.0, 3)])

	_fire()

	assert_float(ActorAttributes.effective(_player, "str")).is_equal(30.0)
	for turn: int in [1, 2]:
		_clock.advance(_player)
		(
			assert_float(ActorAttributes.effective(_player, "str"))
			. override_failure_message("own turn %d of 3 must still read the delta" % turn)
			. is_equal(30.0)
		)
	_clock.advance(_player)
	assert_float(ActorAttributes.effective(_player, "str")).is_equal(33.0)
	assert_array(_player.stat_modifiers).is_empty()


func test_a_timed_attribute_modifier_never_edits_the_stored_base() -> void:
	_prime_and_grant([_timed("attr.str", "add", -3.0, 3)])

	_fire()

	assert_dict(_player.attributes).is_equal(BASE)
	assert_float(ActorAttributes.value(_player.attributes, "str")).is_equal(33.0)
	assert_float(ActorAttributes.effective(_player, "str")).is_equal(30.0)


## The refresh frame replaces the store whole (`arena.gd`), so a delta written
## into it would be gone on the next frame; the derived read survives it.
func test_a_refresh_frame_replacing_the_store_keeps_the_delta_and_still_expires() -> void:
	_prime_and_grant([_timed("attr.str", "add", -3.0, 3)])
	_fire()
	_clock.advance(_player)

	_player.attributes = {
		"dex": 12.0, "str": 64.5, "wis": 90.0, "cha": 3.25, "con": 77.0, "lck": 41.0
	}

	assert_float(ActorAttributes.effective(_player, "str")).is_equal(61.5)
	_clock.advance(_player)
	_clock.advance(_player)
	assert_float(ActorAttributes.effective(_player, "str")).is_equal(64.5)
	assert_array(_player.stat_modifiers).is_empty()


func test_mana_max_minus_three_for_three_turns_restores_exactly_on_the_third_own_turn() -> void:
	for target: String in ["resource.mana.max", "resource.hp.max", "resource.will.max"]:
		_reset_body()
		_grant([_timed(target, "add", -3.0, 3)], "skill:%s" % target)

		_fire()

		(
			assert_float(_max_of(target))
			. override_failure_message("%s after the fire" % target)
			. is_equal(97.0)
		)
		_clock.advance(_player)
		_clock.advance(_player)
		assert_float(_max_of(target)).override_failure_message(target).is_equal(97.0)
		_clock.advance(_player)
		(
			assert_float(_max_of(target))
			. override_failure_message("%s on the third own turn" % target)
			. is_equal(POOL)
		)
		assert_array(_player.stat_modifiers).is_empty()


func test_a_shrunk_maximum_clamps_current_and_expiry_never_raises_current() -> void:
	_prime_and_grant(
		[
			_timed("resource.hp.max", "add", -10.0, 1),
			_timed("resource.will.max", "add", -10.0, 1),
			_timed("resource.mana.max", "add", -40.0, 1),
		]
	)

	_fire()

	assert_float(_player.hp).is_equal(90.0)
	assert_float(_player.will).is_equal(90.0)
	assert_float(_player.mana_component.current).is_equal(60.0)
	_clock.advance(_player)
	assert_float(_player.hp_max).is_equal(POOL)
	assert_float(_player.will_max).is_equal(POOL)
	assert_float(_player.mana_component.mana_params.max_mana).is_equal(POOL)
	(
		assert_float(_player.hp)
		. override_failure_message("expiry restores the maximum, never the current")
		. is_equal(90.0)
	)
	assert_float(_player.will).is_equal(90.0)
	assert_float(_player.mana_component.current).is_equal(60.0)


## The stored delta is the one actually applied, so the reversal lands on the
## authored maximum rather than above it.
func test_a_maximum_never_drops_below_the_floor() -> void:
	_prime_and_grant([_timed("resource.hp.max", "add", -500.0, 1)])

	_fire()

	assert_float(_player.hp_max).is_equal(1.0)
	assert_float(_player.hp).is_equal(1.0)
	assert_float(float(_player.stat_modifiers[0]["delta"])).is_equal(-99.0)
	_clock.advance(_player)
	assert_float(_player.hp_max).is_equal(POOL)


## Decision 3: another writer (the scar cut, the downed ceiling, vitals) can move
## a maximum while a modifier is live, so the reversal floors at 1.0 too.
func test_reversal_floors_each_maximum_at_one_when_another_writer_lowered_it_meanwhile() -> void:
	for target: String in ["resource.hp.max", "resource.will.max", "resource.mana.max"]:
		for path: String in ["expire_due", "clear"]:
			_reset_body()
			StatModifiers.apply(_player, [_prepared(target, "add", 50.0, 1)])
			assert_float(_max_of(target)).override_failure_message(target).is_equal(150.0)
			_set_max(target, 20.0)
			_player.turns_taken += 1

			if path == "expire_due":
				StatModifiers.expire_due(_player)
			else:
				StatModifiers.clear(_player)

			(
				assert_float(_max_of(target))
				. override_failure_message("%s reversed by %s" % [target, path])
				. is_equal(1.0)
			)
			assert_array(_player.stat_modifiers).is_empty()


func test_resource_mul_records_a_whole_delta_and_reverses_it_exactly() -> void:
	_prime_and_grant([_timed("resource.hp.max", "mul", 1.5, 2)])

	_fire()

	assert_float(_player.hp_max).is_equal(150.0)
	assert_float(float(_player.stat_modifiers[0]["delta"])).is_equal(50.0)
	_clock.advance(_player)
	_clock.advance(_player)
	assert_float(_player.hp_max).is_equal(POOL)


## RFC 0015 B5 (#984): the regen targets are applied now, as per-turn entries with
## the add op only; `mul`, `set` and the instant duration stay unprepared.
func test_regen_targets_prepare_to_a_per_turn_entry_for_add_only() -> void:
	var add := StatModifiers.prepare(
		"skill:regen", 0, _timed("resource.hp.regen", "add", 5.0, 3), 1.0, {}, {}
	)
	assert_float(float(add["value"])).is_equal(5.0)
	assert_str(str(add["target"])).is_equal("resource.hp.regen")
	(
		assert_dict(
			StatModifiers.prepare(
				"skill:regen", 0, _timed("resource.will.regen", "mul", 2.0, 3), 1.0, {}, {}
			)
		)
		. is_empty()
	)
	(
		assert_dict(
			StatModifiers.prepare(
				"skill:regen",
				0,
				{
					"target": "resource.will.regen",
					"op": "add",
					"value": 5.0,
					"when": null,
					"duration": "instant"
				},
				1.0,
				{},
				{}
			)
		)
		. is_empty()
	)


## The mirror of the oracle's `_ATTR_CLAMP` (-5.0, 10.0).
func test_an_attribute_add_is_clamped_to_minus_five_and_ten() -> void:
	var low := StatModifiers.prepare("skill:x", 0, _timed("attr.str", "add", -8.0, 3), 1.0, {}, {})
	var high := StatModifiers.prepare("skill:x", 0, _timed("attr.str", "add", 14.0, 3), 1.0, {}, {})
	assert_float(float(low["value"])).is_equal(-5.0)
	assert_float(float(high["value"])).is_equal(10.0)
	_prime_and_grant([_timed("attr.dex", "add", -8.0, 3)])

	_fire()

	assert_float(ActorAttributes.effective(_player, "dex")).is_equal(36.5)


## Attributes are nudged, never multiplied, and `set` is refused on every target.
func test_attribute_mul_and_set_are_never_applied() -> void:
	var effects := [
		_timed("attr.str", "mul", 1.2, 3),
		_timed("attr.dex", "set", 80.0, 3),
		_timed("resource.hp.max", "set", 10.0, 3),
	]
	for effect: Dictionary in effects:
		(
			assert_dict(StatModifiers.prepare("skill:x", 0, effect, 1.0, {}, {}))
			. override_failure_message(str(effect))
			. is_empty()
		)
	_prime_and_grant(effects)

	_fire()

	assert_array(_player.stat_modifiers).is_empty()
	assert_float(ActorAttributes.effective(_player, "str")).is_equal(33.0)
	assert_float(_player.hp_max).is_equal(POOL)


func test_effective_attribute_is_clamped_to_the_zero_to_hundred_scale_only_when_modified() -> void:
	_player.attributes = {"str": 98.0, "dex": 2.0, "con": 120.0}
	_prime_and_grant([_timed("attr.str", "add", 10.0, 3), _timed("attr.dex", "add", -5.0, 3)])

	_fire()

	assert_float(ActorAttributes.effective(_player, "str")).is_equal(100.0)
	assert_float(ActorAttributes.effective(_player, "dex")).is_equal(0.0)
	(
		assert_float(ActorAttributes.effective(_player, "con"))
		. override_failure_message("an unmodified key reads its stored value, unclamped")
		. is_equal(120.0)
	)


## Proficiency 0 is scale 0.6, so -3 becomes -1.8: the oracle scales every
## effect, drawbacks included.
func test_proficiency_scale_applies_to_the_delta() -> void:
	TestSupport.prime_dodge_burst(_player)
	var novice := TestSupport.make_effect_skill(
		[_timed("attr.str", "add", -3.0, 3)], {"id": "skill:novice", "proficiency": 0}
	)
	assert_bool(SkillLedger.apply_grant(PLAYER_ID, novice)).is_true()

	_fire()

	assert_float(ActorAttributes.effective(_player, "str")).is_equal_approx(31.2, EPSILON)


## Decision 1: a body no clock advances never moves `turns_taken`, so its
## modifier stays live however many decisions it resolves.
func test_a_clockless_bare_body_keeps_a_live_modifier() -> void:
	_prime_and_grant([_timed("attr.str", "add", -3.0, 1)])
	_fire()

	for _index: int in 4:
		_player.verb_controller.resolve(VerbParams.OBSERVE, {})

	assert_int(_player.turns_taken).is_equal(0)
	assert_int(_player.stat_modifiers.size()).is_equal(1)
	assert_float(ActorAttributes.effective(_player, "str")).is_equal(30.0)


## Decision 2: the prepared shape carries the scaled value and the turns, never a
## delta or a deadline; `effective_spec` drops every empty result.
func test_prepare_returns_value_turns_and_op_only_and_drops_empty_results() -> void:
	var effect := _timed("resource.hp.max", "mul", 1.5, 4)

	var prepared := StatModifiers.prepare("skill:p", 2, effect, 0.5, {}, {})

	(
		assert_dict(prepared)
		. is_equal(
			{
				"skill": "skill:p",
				"effect": 2,
				"target": "resource.hp.max",
				"op": "mul",
				"value": 1.25,
				"turns": 4,
			}
		)
	)
	_prime_and_grant(
		[
			_timed("attr.str", "add", -3.0, 2),
			_verb_effect(),
			_timed("resource.hp.regen", "mul", 1.0, 2),
			_timed("resource.will.max", "add", 5.0, 2),
		]
	)
	var timed: Array = _interpreted("dodge")[EffectInterpreter.TIMED_MODIFIERS_KEY]
	assert_int(timed.size()).is_equal(2)
	assert_int(int(timed[0]["effect"])).is_equal(0)
	assert_int(int(timed[1]["effect"])).is_equal(3)


# --- acceptance 2: composition and independent expiry -------------------------


func test_two_skills_on_one_attribute_sum_and_expire_independently() -> void:
	TestSupport.prime_dodge_burst(_player)
	_grant([_timed("attr.str", "add", -3.0, 2)], "skill:a")
	_grant([_timed("attr.str", "add", -2.0, 4)], "skill:b")

	_fire()

	var ledger: Array = []
	for skill: Dictionary in SkillLedger.skills_for(PLAYER_ID):
		ledger.append(skill["id"])
	assert_array(_skills_of(_player.stat_modifiers)).is_equal(ledger)
	var expected := [28.0, 28.0, 31.0, 31.0, 33.0]
	assert_float(ActorAttributes.effective(_player, "str")).is_equal(expected[0])
	for turn: int in range(1, expected.size()):
		_clock.advance(_player)
		(
			assert_float(ActorAttributes.effective(_player, "str"))
			. override_failure_message("after own turn %d" % turn)
			. is_equal(expected[turn])
		)


func test_two_effects_in_one_skill_keep_effect_order() -> void:
	_prime_and_grant([_timed("attr.str", "add", -3.0, 2), _timed("attr.dex", "add", -2.0, 3)])

	_fire()

	assert_int(_player.stat_modifiers.size()).is_equal(2)
	assert_int(int(_player.stat_modifiers[0]["effect"])).is_equal(0)
	assert_str(str(_player.stat_modifiers[0]["target"])).is_equal("attr.str")
	assert_int(int(_player.stat_modifiers[1]["effect"])).is_equal(1)
	assert_str(str(_player.stat_modifiers[1]["target"])).is_equal("attr.dex")


## `mul` does not commute with `add`, so ledger order is a real choice: 100 * 1.5
## + 10 is 160, and (100 + 10) * 1.5 is 165.
func test_resource_mul_then_add_composes_in_ledger_order() -> void:
	TestSupport.prime_dodge_burst(_player)
	_grant([_timed("resource.hp.max", "mul", 1.5, 3)], "skill:mul")
	_grant([_timed("resource.hp.max", "add", 10.0, 3)], "skill:add")
	_fire()
	assert_float(_player.hp_max).is_equal(160.0)

	StatModifiers.clear(_player)
	assert_float(_player.hp_max).is_equal(POOL)
	SkillLedger.clear()
	_grant([_timed("resource.hp.max", "add", 10.0, 3)], "skill:add")
	_grant([_timed("resource.hp.max", "mul", 1.5, 3)], "skill:mul")
	_fire()

	assert_float(_player.hp_max).is_equal(165.0)


## One live entry per (skill id, effect index): a re-fire moves the deadline and
## nothing else.
func test_a_refire_while_live_refreshes_instead_of_stacking() -> void:
	_prime_and_grant(
		[_timed("attr.str", "add", -3.0, 3), _timed("resource.hp.max", "add", -10.0, 3)]
	)
	_fire()
	_clock.advance(_player)
	_clock.advance(_player)

	_fire()

	assert_int(_player.stat_modifiers.size()).is_equal(2)
	assert_float(ActorAttributes.effective(_player, "str")).is_equal(30.0)
	assert_float(_player.hp_max).is_equal(90.0)
	for entry: Dictionary in _player.stat_modifiers:
		assert_int(int(entry["until_turn"])).is_equal(5)


func test_an_instant_or_while_duration_on_attr_or_resource_is_unapplied() -> void:
	var instant := _timed("attr.str", "add", -3.0, 3)
	instant["duration"] = "instant"
	var held := _timed("resource.hp.max", "add", -10.0, 3)
	held["duration"] = "while"
	_prime_and_grant([instant, held])

	_fire()

	assert_array(_player.stat_modifiers).is_empty()
	assert_float(ActorAttributes.effective(_player, "str")).is_equal(33.0)
	assert_float(_player.hp_max).is_equal(POOL)


## `when` is read once, at fire time, against the verb's ctx.
func test_a_false_when_does_not_apply() -> void:
	var gated := _timed("attr.str", "add", -3.0, 3)
	gated["when"] = {"field": "hp_pct", "op": "lt", "value": 25}
	var open := _timed("attr.dex", "add", -2.0, 3)
	open["when"] = {"field": "hp_pct", "op": "gt", "value": 25}
	_prime_and_grant([gated, open])

	_fire()

	assert_array(_targets_of(_player.stat_modifiers)).is_equal(["attr.dex"])
	assert_float(ActorAttributes.effective(_player, "str")).is_equal(33.0)


## The skill's mana-cost gate: applied only when `_apply` is reached, so a refused
## press gives no free buff and a skill the pool cannot carry does not fire.
func test_a_refused_or_gated_verb_applies_no_modifier() -> void:
	_prime_and_grant([_timed("attr.str", "add", -3.0, 3)])
	_player.cooldowns[VerbParams.DODGE] = _player.turn_count + 10
	_player.mana_component.reset()

	var refused := _player.verb_controller.resolve(VerbParams.DODGE, {})

	assert_str(str(refused["outcome"])).is_equal("fail")
	assert_array(_player.stat_modifiers).is_empty()
	SkillLedger.clear()
	var dear := TestSupport.make_effect_skill(
		[_timed("attr.str", "add", -3.0, 3)], {"id": "skill:dear", "costs": {"mana": 120.0}}
	)
	assert_bool(SkillLedger.apply_grant(PLAYER_ID, dear)).is_true()
	var gated := _fire()
	assert_array(gated["skills_fired"]).is_empty()
	assert_array(_player.stat_modifiers).is_empty()


func test_a_verb_only_skill_adds_nothing_and_effective_spec_returns_an_empty_timed_list() -> void:
	_prime_and_grant([_verb_effect()])

	_fire()

	assert_array(_player.stat_modifiers).is_empty()
	assert_array(_interpreted("dodge")[EffectInterpreter.TIMED_MODIFIERS_KEY]).is_equal([])


func test_clear_reverses_every_resource_delta_and_empties_the_list() -> void:
	_prime_and_grant(
		[
			_timed("resource.hp.max", "add", -10.0, 5),
			_timed("resource.will.max", "add", 10.0, 5),
			_timed("resource.mana.max", "add", -3.0, 5),
			_timed("attr.str", "add", -3.0, 5),
		]
	)
	_fire()
	assert_int(_player.stat_modifiers.size()).is_equal(4)

	StatModifiers.clear(_player)

	assert_array(_player.stat_modifiers).is_empty()
	assert_float(_player.hp_max).is_equal(POOL)
	assert_float(_player.will_max).is_equal(POOL)
	assert_float(_player.mana_component.mana_params.max_mana).is_equal(POOL)
	assert_float(ActorAttributes.effective(_player, "str")).is_equal(33.0)


## Decision 2: a client's copy only ever receives the list by replication, so
## `expire_due` and `clear` carry `apply`'s `is_replica` guard.
func test_expire_due_and_clear_are_no_ops_on_a_replica() -> void:
	var side := _replica_side()
	var replica: PlayerActor = auto_free(TestSupport.make_player("player:replica"))
	(side["root"] as Node).add_child(replica)
	assert_bool(ActorAttributes.is_replica(replica)).is_true()
	var entry := {
		"skill": "skill:r",
		"effect": 0,
		"target": "resource.hp.max",
		"delta": -10.0,
		"until_turn": 1
	}
	replica.hp_max = 90.0
	replica.stat_modifiers = [entry]
	replica.turns_taken = 5

	StatModifiers.expire_due(replica)
	StatModifiers.clear(replica)
	StatModifiers.apply(replica, [_prepared("attr.str", "add", -3.0, 3)])
	TimelineClock.new().advance(replica)

	assert_array(replica.stat_modifiers).is_equal([entry])
	assert_float(replica.hp_max).is_equal(90.0)
	(side["root"] as Node).remove_child(replica)
	_free_replica_side(side)


## `wis` reads the effective value; its setter still writes the stored base.
func test_wis_reads_effective_and_writes_the_stored_base() -> void:
	_prime_and_grant([_timed("attr.wis", "add", -3.0, 3)])
	_fire()

	assert_float(_player.wis).is_equal(25.25)
	_player.wis = 60.0

	assert_float(float(_player.attributes["wis"])).is_equal(60.0)
	assert_float(_player.wis).is_equal(57.0)


func test_the_same_schedule_twice_gives_identical_modifier_lists() -> void:
	var first := _modifier_history("player:first", Vector2(0.0, 1000.0))
	var second := _modifier_history("player:second", Vector2(0.0, 3000.0))

	assert_int(first.size()).is_equal(4)
	assert_array(second).is_equal(first)


## Decision 8: crouch is not a turn action, so its firing spends no own turn and
## a skill it fires keeps all n of its turns for after it.
func test_a_trigger_outside_turn_actions_expires_on_the_nth_later_advance() -> void:
	assert_bool(TurnBasedCombat.TURN_ACTIONS.has(VerbParams.CROUCH)).is_false()
	_prime_and_grant([_timed("attr.str", "add", -3.0, 3)])
	var before := _player.turns_taken
	_player.cooldowns.clear()
	_player.mana_component.reset()

	var event := _player.verb_controller.resolve(VerbParams.CROUCH, {})

	assert_str(str(event["outcome"])).is_equal("success")
	assert_array(event["skills_fired"]).contains_exactly(["skill:mods"])
	assert_int(_player.turns_taken).is_equal(before)
	for turn: int in [1, 2]:
		_clock.advance(_player)
		(
			assert_float(ActorAttributes.effective(_player, "str"))
			. override_failure_message("later advance %d of 3" % turn)
			. is_equal(30.0)
		)
	_clock.advance(_player)
	assert_array(_player.stat_modifiers).is_empty()


# --- acceptance 3: replay ------------------------------------------------------


func test_a_run_with_no_attr_or_resource_skill_leaves_no_modifier_and_events_unchanged() -> void:
	var replay_id := "player:replay"
	var reach := (
		TestSupport
		. make_effect_skill(
			[
				{
					"target": "verb.strike.range",
					"op": "add",
					"value": RANGE_WIDENING_PX,
					"when": null,
					"duration": "instant",
				}
			],
			{"id": "skill:long-reach"}
		)
	)
	assert_bool(SkillLedger.apply_grant(replay_id, reach)).is_true()

	var events := _run_schedule(replay_id, Vector2(0.0, 5000.0))

	assert_array(events).has_size(SCHEDULE.size())
	assert_array(events[SCHEDULE.size() - 1]["skills_fired"]).contains_exactly(["skill:long-reach"])
	for event: Dictionary in events:
		assert_array(event.keys()).is_equal(EVENT_KEYS)
	var body: PlayerActor = _replay_players[replay_id]
	assert_array(body.stat_modifiers).is_empty()
	for key: String in ActorAttributes.ATTRIBUTE_KEYS:
		assert_float(ActorAttributes.effective(body, key)).is_equal(
			ActorAttributes.value(body.attributes, key)
		)


# --- helpers -------------------------------------------------------------------


## A simple `{"turns": turns}` effect on `target`.
func _timed(target: String, op: String, value: float, turns: int) -> Dictionary:
	return {"target": target, "op": op, "value": value, "when": null, "duration": {"turns": turns}}


## A verb-only effect: no attribute or resource target.
func _verb_effect() -> Dictionary:
	return {
		"target": "verb.dodge.range", "op": "add", "value": 40, "when": null, "duration": "instant"
	}


## What `StatModifiers.prepare` makes of `_timed(...)` at full scale.
func _prepared(target: String, op: String, value: float, turns: int) -> Dictionary:
	return StatModifiers.prepare("skill:direct", 0, _timed(target, op, value, turns), 1.0, {}, {})


func _grant(effects: Array, skill_id: String) -> void:
	assert_bool(TestSupport.grant_to(_player, effects, skill_id)).is_true()


## Primes `dodge_burst`, then grants `effects` as `skill:mods`, so no priming
## dodge fires it.
func _prime_and_grant(effects: Array) -> void:
	TestSupport.prime_dodge_burst(_player)
	_grant(effects, "skill:mods")


## The firing dodge, with the cooldowns and the pool cleared first.
func _fire() -> Dictionary:
	return TestSupport.resolve_dodge(_player)


func _interpreted(verb: String) -> Dictionary:
	var spec := _player.verb_controller.verb_params.get_spec(verb)
	return EffectInterpreter.effective_spec(_player, verb, spec, TestSupport.make_ctx())


## A fresh body state for a looped case: no modifier, full pools, an empty
## ledger, and `dodge_burst` primed again with nothing granted to fire.
func _reset_body() -> void:
	StatModifiers.clear(_player)
	SkillLedger.clear()
	_player.hp_max = POOL
	_player.will_max = POOL
	_player.mana_component.mana_params.max_mana = POOL
	_player.hp = POOL
	_player.will = POOL
	_player.mana_component.reset()
	_player.turns_taken = 0
	_clock = TimelineClock.new()
	TestSupport.prime_dodge_burst(_player)
	_player.mana_component.reset()


func _max_of(target: String) -> float:
	match target:
		"resource.hp.max":
			return _player.hp_max
		"resource.will.max":
			return _player.will_max
		_:
			return _player.mana_component.mana_params.max_mana


func _set_max(target: String, number: float) -> void:
	match target:
		"resource.hp.max":
			_player.hp_max = number
		"resource.will.max":
			_player.will_max = number
		_:
			_player.mana_component.mana_params.max_mana = number


func _skills_of(entries: Array) -> Array:
	var out: Array = []
	for entry: Dictionary in entries:
		out.append(entry["skill"])
	for entry: Dictionary in entries:
		assert_array(entry.keys()).is_equal(ENTRY_KEYS)
	return out


func _targets_of(entries: Array) -> Array:
	var out: Array = []
	for entry: Dictionary in entries:
		out.append(entry["target"])
	return out


## One body's modifier list after the fire and after each of three own turns,
## from one fixed schedule.
func _modifier_history(actor_id: String, at: Vector2) -> Array:
	var body: PlayerActor = auto_free(TestSupport.make_player(actor_id))
	add_child(body)
	body.global_position = at
	var enemy: EnemySquare = auto_free(TestSupport.make_enemy("%s:mark" % actor_id))
	add_child(enemy)
	enemy.global_position = at + Vector2(40.0, 0.0)
	body.attributes = BASE.duplicate()
	TestSupport.prime_dodge_burst(body)
	var effects := [_timed("attr.str", "add", -3.0, 2), _timed("resource.hp.max", "mul", 1.2, 3)]
	assert_bool(TestSupport.grant_to(body, effects, "skill:same")).is_true()
	var clock := TimelineClock.new()
	var history: Array = []
	TestSupport.resolve_dodge(body)
	history.append([body.stat_modifiers.duplicate(true), body.hp_max])
	for _turn: int in 3:
		clock.advance(body)
		history.append([body.stat_modifiers.duplicate(true), body.hp_max])
	return history


## `test_play_driver_differential.gd`'s `_run_schedule`, copied: SCHEDULE for one
## actor, returning the events it emitted in order. Keeps the body for the case.
func _run_schedule(actor_id: String, at: Vector2) -> Array:
	var player: PlayerActor = auto_free(TestSupport.make_player(actor_id))
	add_child(player)
	player.global_position = at
	_replay_players[actor_id] = player
	var enemy: EnemySquare = auto_free(TestSupport.make_enemy("%s:mark" % actor_id))
	add_child(enemy)
	var gap := STRIKE_GAP_PX + player.half_extent() + enemy.half_extent()
	enemy.global_position = at + Vector2(gap, 0.0)

	for verb in SCHEDULE:
		var aim := {"shape": "swing", "target": enemy} if verb == "strike" else {}
		player.verb_controller.request_verb(verb, aim)

	var emitted: Array = []
	for event: Dictionary in EventSink.events():
		if event["actor"] == actor_id:
			emitted.append(event)
	return emitted


## A subtree whose multiplayer API holds a client peer that never connects, so a
## body added under it is a replica (`ActorAttributes.is_replica`).
func _replica_side() -> Dictionary:
	var root := Node.new()
	root.name = "ReplicaRoot"
	get_tree().root.add_child(root)
	var api := SceneMultiplayer.new()
	var peer := ENetMultiplayerPeer.new()
	assert_int(peer.create_client("127.0.0.1", 9)).is_equal(OK)
	api.multiplayer_peer = peer
	get_tree().set_multiplayer(api, root.get_path())
	return {"root": root, "peer": peer, "api": api}


func _free_replica_side(side: Dictionary) -> void:
	var root: Node = side["root"]
	(side["api"] as SceneMultiplayer).multiplayer_peer = null
	(side["peer"] as ENetMultiplayerPeer).close()
	get_tree().set_multiplayer(null, root.get_path())
	root.free()


## R2 (RFC 0015 B1): `resource.body.max` is a resource target. A body-max add moves
## the body maximum and never mana's, and a shrunk maximum clamps the body current.
func test_a_body_max_add_moves_the_body_maximum_and_leaves_mana_alone() -> void:
	var actor: PlayerActor = auto_free(TestSupport.make_player())
	add_child(actor)
	var effect := {
		"target": "resource.body.max",
		"op": "add",
		"value": -20.0,
		"when": null,
		"duration": {"turns": 2},
	}
	var prepared := StatModifiers.prepare("skill:body", 0, effect, 1.0, {}, {})
	assert_bool(prepared.is_empty()).is_false()

	StatModifiers.apply(actor, [prepared])

	assert_float(actor.body_component.body_params.max_body).is_equal_approx(130.0, 0.001)
	assert_float(actor.body_component.current).is_equal_approx(130.0, 0.001)
	assert_float(actor.mana_component.mana_params.max_mana).is_equal_approx(100.0, 0.001)
