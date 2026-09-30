extends GdUnitTestSuite

# RFC 0004 B3: a refresh frame's `verbs` object is an absolute, additive per-verb
# offset the oracle has already clamped (D-VERBMOD). This suite pins the layer
# itself — what `VerbController.apply_verb_modifiers` agrees to store, what
# `EffectInterpreter.apply_verb_modifier` composes, and that the real-time and
# turn-based resolution paths both read the modified columns rather than the
# authored ones.
#
# The composition order against a granted skill's own effects lives in
# `test_effect_interpreter.gd`, where the skills already are.

## Base `verb_params.dodge` columns, restated so a failure reads as "the layer
## moved it" rather than as a mystery number. Mirrors `test_effect_interpreter
## .gd:18-23`; deliberately file-local rather than hoisted into `test_support.gd`,
## which is a cleanup of its own.
const BASE_DODGE_COOLDOWN_TURNS := 1
const BASE_DODGE_COST := 22.0

var _arena: Arena
var _player: PlayerActor
var _opponent: EnemySquare


## Bare nodes, the shape `test_effect_interpreter.gd:36` uses. The opponent at
## 40px is what puts the caster in combat, and only there is a verb's cost
## charged at all (D-MANA). There is no `Arena` here, so `Arena.containing`
## returns null and the turn controller never gets a say — the three turn-based
## cases build their own arena through `_arena_battle()` instead.
func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	DamageNumbers.clear()
	_player = auto_free(TestSupport.make_player("player:mod"))
	add_child(_player)
	_opponent = auto_free(TestSupport.make_enemy("enemy:mod"))
	add_child(_opponent)
	_player.global_position = Vector2.ZERO
	_opponent.global_position = Vector2(40.0, 0.0)


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


## An arena with the turn controller live, shaped like
## `test_turn_based_battle.gd:14-24`. A turn-based case cannot be built on the
## bare nodes above: `resolve` reaches the turn controller only through
## `Arena.containing`, so a bare-node "turn-based" case would silently degrade
## into a second real-time one. The bare pair stays parented to the suite and is
## simply not used by the case that calls this — `Actor.peers()` is a sibling
## search, so the two fixtures never see each other.
func _arena_battle() -> void:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.turn_controller.enabled = true
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	_opponent = auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:mod", Vector2(40.0, 0.0)))


## One dodge, with the cooldown and the pool cleared first so the gate cannot
## refuse it — the same three lines `test_effect_interpreter.gd:77` uses, and for
## the same reason: a refused dodge never reaches `_apply`.
func _dodge() -> Dictionary:
	_player.cooldowns.clear()
	_player.mana_component.reset()
	return _player.verb_controller.resolve("dodge", {})


func test_apply_verb_modifiers_adds_each_of_the_four_columns() -> void:
	var base := _player.verb_controller.verb_params.get_spec("dodge")

	var layered := (
		EffectInterpreter
		. apply_verb_modifier(
			base,
			"dodge",
			{
				"dodge":
				{
					"cost": -5.0,
					"range": 12.5,
					"cooldown_turns": 2.0,
					"power": 3.0,
				}
			}
		)
	)

	assert_float(layered.cost).is_equal_approx(17.0, 0.001)
	assert_float(layered.range).is_equal_approx(152.5, 0.001)
	assert_int(layered.cooldown_turns).is_equal(BASE_DODGE_COOLDOWN_TURNS + 2)
	assert_float(layered.power).is_equal_approx(3.0, 0.001)


func test_an_unlayered_modified_spec_is_the_live_sub_resource() -> void:
	var controller := _player.verb_controller

	var spec := controller.modified_spec(VerbParams.DODGE)

	assert_bool(spec == controller.verb_params.get_spec(VerbParams.DODGE)).is_true()


func test_a_cooldown_turns_modifier_changes_the_effective_cooldown() -> void:
	_player.verb_controller.apply_verb_modifiers({"dodge": {"cooldown_turns": 1.0}})

	var layered := _player.verb_controller.modified_spec(VerbParams.DODGE)

	assert_int(layered.cooldown_turns).is_equal(BASE_DODGE_COOLDOWN_TURNS + 1)


func test_integer_columns_round_rather_than_truncate() -> void:
	# The oracle's deltas are floats — the schema's column type is `number` — so
	# 1 + 0.6 turns has to land where `_fold`'s own INT_FIELDS rounding would
	# put it rather than on the 1 a truncating cast would give.
	var base := _player.verb_controller.verb_params.get_spec("dodge")

	var layered := EffectInterpreter.apply_verb_modifier(
		base, "dodge", {"dodge": {"cooldown_turns": 0.6}}
	)

	assert_int(layered.cooldown_turns).is_equal(2)


func test_a_result_is_never_negative() -> void:
	# A negative cost would refund mana on every press. A3 clamps the magnitude
	# on the oracle; the floor here is what makes a base the oracle has not seen
	# — a RunState upgrade, a DebugLoadout write — safe anyway.
	var base := _player.verb_controller.verb_params.get_spec("dodge")

	var layered := EffectInterpreter.apply_verb_modifier(
		base, "dodge", {"dodge": {"cost": -1000.0}}
	)

	assert_float(layered.cost).is_equal_approx(0.0, 0.001)


func test_an_empty_or_unnamed_verb_layers_nothing_and_never_aliases() -> void:
	var base := _player.verb_controller.verb_params.get_spec("dodge")

	var empty := EffectInterpreter.apply_verb_modifier(base, "dodge", {})
	var other := EffectInterpreter.apply_verb_modifier(base, "dodge", {"strike": {"power": 9.0}})

	(
		assert_object(empty)
		. override_failure_message("the layer always returns a duplicate, never the live spec")
		. is_not_same(base)
	)
	assert_int(empty.cooldown_turns).is_equal(BASE_DODGE_COOLDOWN_TURNS)
	assert_float(empty.cost).is_equal_approx(BASE_DODGE_COST, 0.001)
	(
		assert_float(other.power)
		. override_failure_message("another verb's offset has nothing to say about a dodge")
		. is_equal_approx(0.0, 0.001)
	)
	empty.cooldown_turns = 9
	(
		assert_int(base.cooldown_turns)
		. override_failure_message("editing the returned copy must not reach the base spec")
		. is_equal(BASE_DODGE_COOLDOWN_TURNS)
	)


func test_unknown_verbs_and_columns_are_dropped_on_apply() -> void:
	# The schema and `ContractLinkChecks` already refuse both on the wire. The
	# filter here is what stops a direct call storing garbage that would then
	# replicate to every peer (D-VERBS).
	_player.verb_controller.apply_verb_modifiers(
		{"flurry": {"cost": 1.0}, "dodge": {"wat": 1.0, "cost": -2.0}}
	)

	assert_dict(_player.verb_controller.verb_modifiers).is_equal({"dodge": {"cost": -2.0}})


func test_a_second_frame_replaces_rather_than_accumulates() -> void:
	# The oracle's `verbs` object is an absolute, complete set derived from
	# current proficiency, so a later frame is the whole truth about this body —
	# the same treatment `apply_vitals` gives a vitals frame, and the reason a
	# reconnect's resend cannot double-count.
	var controller := _player.verb_controller
	controller.apply_verb_modifiers({"dodge": {"cost": -5.0}})

	controller.apply_verb_modifiers({"strike": {"power": 2.0}})

	assert_dict(controller.verb_modifiers).is_equal({"strike": {"power": 2.0}})
	(
		assert_float(controller.modified_spec(VerbParams.DODGE).cost)
		. override_failure_message("a verb the new frame does not name is back at its base")
		. is_equal_approx(BASE_DODGE_COST, 0.001)
	)

	controller.apply_verb_modifiers({"strike": {"power": 2.0}})

	(
		assert_dict(controller.verb_modifiers)
		. override_failure_message("re-applying the identical frame is a no-op")
		. is_equal({"strike": {"power": 2.0}})
	)


func test_a_frame_with_an_empty_verbs_object_clears_the_layer() -> void:
	var controller := _player.verb_controller
	controller.apply_verb_modifiers({"dodge": {"cost": -5.0}})

	controller.apply_verb_modifiers({})

	assert_dict(controller.verb_modifiers).is_empty()
	assert_float(controller.modified_spec(VerbParams.DODGE).cost).is_equal_approx(
		BASE_DODGE_COST, 0.001
	)


## One extra turn of cooldown on a one-turn dodge leaves exactly one of the
## body's own turns still to wait once the dodge has resolved.
func test_realtime_resolve_reads_the_modified_cooldown_and_cost() -> void:
	_player.verb_controller.apply_verb_modifiers({"dodge": {"cooldown_turns": 1.0, "cost": -5.0}})

	_dodge()

	(
		assert_int(_player.verb_controller.cooldown_remaining_turns("dodge"))
		. override_failure_message("the gate counts the modified cooldown, not the authored one")
		. is_equal(1)
	)
	(
		assert_float(_player.mana_component.current)
		. override_failure_message("the press is charged the modified cost")
		. is_equal_approx(100.0 - (BASE_DODGE_COST - 5.0), 0.5)
	)


func test_turn_based_resolve_reads_the_modified_cooldown_and_cost() -> void:
	_arena_battle()
	_player.verb_controller.apply_verb_modifiers({"dodge": {"cooldown_turns": 1.0, "cost": -5.0}})
	_arena.turn_controller.begin_battle(_player)

	_dodge()

	(
		assert_int(_player.verb_controller.cooldown_remaining_turns("dodge"))
		. override_failure_message(
			"a decision taken in turn order reads the same modified cooldown"
		)
		. is_equal(1)
	)
	(
		assert_float(_player.mana_component.current)
		. override_failure_message("the turn-based press is charged the modified cost too")
		. is_equal_approx(100.0 - (BASE_DODGE_COST - 5.0), 0.5)
	)


func test_turn_based_reach_reads_the_modified_range() -> void:
	# Observe's 260px is the widest targeted reach in the table, so it is the one
	# that sets D-TURN's fight-start radius. Widening it widens the radius; the
	# curve behind the number is future balance work, not this ticket's.
	_arena_battle()
	assert_float(TurnBasedCombat.reach_px(_player)).is_equal_approx(260.0, 0.001)

	_player.verb_controller.apply_verb_modifiers({"observe": {"range": 40.0}})

	(
		assert_float(TurnBasedCombat.reach_px(_player))
		. override_failure_message("a range offset widens the radius a fight begins inside")
		. is_equal_approx(300.0, 0.001)
	)


func test_hostile_resolve_reads_its_own_empty_layer() -> void:
	_arena_battle()
	_player.verb_controller.apply_verb_modifiers({"strike": {"power": 40.0, "cooldown_turns": 5.0}})
	_opponent.mana_component.reset()
	var hp_before := _player.hp

	var event := _opponent.verb_controller.resolve("strike", {"target": _player})

	assert_str(event["outcome"]).is_equal("success")
	(
		assert_dict(_opponent.verb_controller.verb_modifiers)
		. override_failure_message("a modifier belongs to the body it grew on, not to the arena")
		. is_empty()
	)
	(
		assert_float(_player.hp)
		. override_failure_message("the hostile swings its own authored power, not the player's")
		. is_equal_approx(hp_before - 12.0, 0.001)
	)


## B2's first acceptance (D-COOLDOWN): a cooldown counts the body's own turns,
## not time. Nothing here waits or reads a clock — the fixture has no `Arena` —
## so the outcome is the same at any frame rate, `--fixed-fps 30` or none.
func test_a_two_turn_cooldown_refuses_the_next_turn_and_accepts_the_one_after() -> void:
	_player.verb_controller.verb_params.strike.cooldown_turns = 2
	var outcomes: Array[String] = []
	for _turn in 3:
		_player.mana_component.reset()
		var event := _player.verb_controller.resolve("strike", {"target": _opponent})
		outcomes.append(str(event["outcome"]))

	(
		assert_array(outcomes)
		. override_failure_message("strike at cooldown_turns = 2 across three own turns")
		. is_equal(["success", "fail", "success"])
	)
	assert_int(_player.verb_controller.cooldown_remaining_turns("strike")).is_equal(1)


## A refused press is still the body's decision for that turn, so it spends one
## of the turns the cooldown is counting — the refusal above is what lets the
## third strike through.
func test_a_refused_verb_still_spends_the_bodys_turn() -> void:
	_player.verb_controller.verb_params.strike.cooldown_turns = 2
	_player.mana_component.reset()
	_player.verb_controller.resolve("strike", {"target": _opponent})
	var before := _player.turn_count

	_player.verb_controller.resolve("strike", {"target": _opponent})

	assert_int(_player.turn_count).is_equal(before + 1)


## A stance is not a decision (D-TURN's `TURN_ACTIONS`), so pressing one never
## counts down a cooldown — otherwise a crouch between two observes would buy
## the second one early.
func test_a_stance_press_does_not_spend_a_turn() -> void:
	_player.verb_controller.verb_params.observe.cooldown_turns = 2
	_player.verb_controller.resolve("observe", {"target": _opponent})
	var before := _player.turn_count

	_player.verb_controller.resolve("crouch", {})
	var event := _player.verb_controller.resolve("observe", {"target": _opponent})

	assert_int(_player.turn_count).is_equal(before + 1)
	assert_str(event["outcome"]).is_equal("fail")
