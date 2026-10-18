extends GdUnitTestSuite

# The three acceptance criteria of #75: a granted skill whose trigger matches
# changes what the verb resolves to, an off-grammar effect never reaches the
# ledger (see test_skill_ledger.gd), and the same input schedule diverges with a
# skill granted (see test_play_driver_differential.gd).
#
# Every fold runs on the authority inside `VerbController.resolve` (D-AUTH), so
# these drive `resolve` directly rather than pressing input actions.
#
# A3: trigger matching reads only the actor's *already-submitted* history, never
# the verb in flight. `dodge_burst` is count: 3, so the fourth dodge is the first
# one that resolves with the pattern already complete behind it.
#
# RFC 0012 B6: an `attr.*` or `resource.*` effect never folds into a verb spec.
# A `{"turns": n}` one rides out under `timed_modifiers`, the result's sixth key;
# what it does to the body is `test_stat_modifiers.gd`'s.

## What `_widening_skill` adds to dodge's range: large enough that a folded range
## cannot be mistaken for the base one.
const WIDENING := 240.0
const TERRAIN_HEAT := {"field": "terrain", "op": "eq", "value": "heat"}

var _player: PlayerActor
var _opponent: EnemySquare
var _log: TestSupport.LogCapture


## The opponent is what puts the caster in combat: since B4 a verb's mana cost is
## charged only there (D-MANA), and half this suite's cases are about what a fold
## does to that cost. A body standing alone would resolve everything for free and
## the assertions would read as folds that never happened.
func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_player = auto_free(TestSupport.make_player("player:interp"))
	add_child(_player)
	_opponent = auto_free(TestSupport.make_enemy("enemy:interp"))
	add_child(_opponent)
	_player.global_position = Vector2.ZERO
	_opponent.global_position = Vector2(40.0, 0.0)


func after_test() -> void:
	TestSupport.stop_log_capture(_log)
	_log = null
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## A skill that widens dodge's range, at full proficiency so the proficiency
## scale is 1.0 and the fold is the authored number. Range rather than the
## response window D-WINDOW removed: it is a column the fold still writes, so
## every case below still exercises the same trigger, gate and fold path.
func _widening_skill(overrides: Dictionary = {}) -> Dictionary:
	return (
		TestSupport
		. make_effect_skill(
			[
				{
					"target": "verb.dodge.range",
					"op": "add",
					"value": WIDENING,
					"when": null,
					"duration": "instant",
				}
			],
			overrides
		)
	)


## What the next dodge would fold to, read off `effective_spec` directly: no
## live reading shows a folded `range` the way the i-frame timer showed a
## folded window.
func _next_dodge_spec() -> VerbSpec:
	var interpreted := EffectInterpreter.effective_spec(
		_player,
		"dodge",
		_player.verb_controller.verb_params.get_spec("dodge"),
		TestSupport.make_ctx()
	)
	return interpreted["spec"]


## Guards `TestSupport.BASE_DODGE_*`, which `test_verb_modifiers.gd` also reads.
func test_the_base_dodge_columns_are_what_these_tests_assume() -> void:
	var spec := _player.verb_controller.verb_params.get_spec("dodge")

	assert_int(spec.cooldown_turns).is_equal(TestSupport.BASE_DODGE_COOLDOWN_TURNS)
	assert_float(spec.cost).is_equal_approx(TestSupport.BASE_DODGE_COST, 0.001)
	assert_float(spec.range).is_equal_approx(TestSupport.BASE_DODGE_RANGE, 0.001)


func test_a_granted_skills_effect_widens_dodge_range_after_its_trigger_fires() -> void:
	assert_bool(SkillLedger.apply_grant("player:interp", _widening_skill())).is_true()
	TestSupport.prime_dodge_burst(_player)

	var event := TestSupport.resolve_dodge(_player)

	assert_array(event["skills_fired"]).contains_exactly(["skill:test"])
	var widened := TestSupport.BASE_DODGE_RANGE + WIDENING
	(
		assert_float(_next_dodge_spec().range)
		. override_failure_message("a matched dodge_burst should widen the range to %.0f" % widened)
		. is_equal_approx(widened, 0.001)
	)


func test_a_cooldown_turns_effect_changes_the_effective_cooldown() -> void:
	var skill := _widening_skill(
		{
			"effects":
			[
				{
					"target": "verb.dodge.cooldown_turns",
					"op": "add",
					"value": 1,
					"when": null,
					"duration": "instant",
				}
			],
		}
	)
	assert_bool(SkillLedger.apply_grant("player:interp", skill)).is_true()
	TestSupport.prime_dodge_burst(_player)

	var interpreted := EffectInterpreter.effective_spec(
		_player,
		"dodge",
		_player.verb_controller.verb_params.get_spec("dodge"),
		TestSupport.make_ctx()
	)

	var folded: VerbSpec = interpreted["spec"]
	assert_int(folded.cooldown_turns).is_equal(TestSupport.BASE_DODGE_COOLDOWN_TURNS + 1)


## B2's third acceptance, end to end rather than read off the folded spec: a
## skill adding a turn to dodge's cooldown is what the gate then counts, so the
## body's very next dodge is refused and the one after it goes through.
func test_a_cooldown_turns_skill_changes_how_many_turns_the_gate_refuses() -> void:
	var skill := _widening_skill(
		{
			"effects":
			[
				{
					"target": "verb.dodge.cooldown_turns",
					"op": "add",
					"value": 1,
					"when": null,
					"duration": "instant",
				}
			],
		}
	)
	assert_bool(SkillLedger.apply_grant("player:interp", skill)).is_true()
	TestSupport.prime_dodge_burst(_player)

	var fired := TestSupport.resolve_dodge(_player)
	_player.mana_component.reset()
	var next := _player.verb_controller.resolve("dodge", {})
	_player.mana_component.reset()
	var after := _player.verb_controller.resolve("dodge", {})

	assert_array(fired["skills_fired"]).contains_exactly(["skill:test"])
	(
		assert_str(next["outcome"])
		. override_failure_message("two turns of cooldown refuse the body's next dodge")
		. is_equal("fail")
	)
	assert_str(after["outcome"]).is_equal("success")


func test_a_cooldown_turns_multiplier_scales_the_turn_count() -> void:
	var skill := _widening_skill(
		{
			"effects":
			[
				{
					"target": "verb.dodge.cooldown_turns",
					"op": "mul",
					"value": 3.0,
					"when": null,
					"duration": "instant",
				}
			],
		}
	)
	assert_bool(SkillLedger.apply_grant("player:interp", skill)).is_true()
	TestSupport.prime_dodge_burst(_player)

	var interpreted := EffectInterpreter.effective_spec(
		_player,
		"dodge",
		_player.verb_controller.verb_params.get_spec("dodge"),
		TestSupport.make_ctx()
	)

	var folded: VerbSpec = interpreted["spec"]
	assert_int(folded.cooldown_turns).is_equal(TestSupport.BASE_DODGE_COOLDOWN_TURNS * 3)


func test_a_cooldown_turns_set_is_the_turn_count_itself() -> void:
	var spec := _player.verb_controller.verb_params.get_spec("dodge").duplicate(true)
	(
		EffectInterpreter
		. _fold(
			spec,
			"dodge",
			{
				"target": "verb.dodge.cooldown_turns",
				"op": "set",
				"value": 2,
			},
			1.0,
			{},
			{}
		)
	)

	assert_int(spec.cooldown_turns).is_equal(2)


func test_an_unsupported_cooldown_operation_is_ignored() -> void:
	var spec := _player.verb_controller.verb_params.get_spec("dodge").duplicate(true)
	(
		EffectInterpreter
		. _fold(
			spec,
			"dodge",
			{
				"target": "verb.dodge.cooldown_turns",
				"op": "divide",
				"value": 2,
			},
			1.0,
			{},
			{}
		)
	)

	assert_int(spec.cooldown_turns).is_equal(TestSupport.BASE_DODGE_COOLDOWN_TURNS)


func test_no_granted_skill_leaves_verb_resolution_unchanged() -> void:
	TestSupport.prime_dodge_burst(_player)

	TestSupport.resolve_dodge(_player)

	(
		assert_float(_next_dodge_spec().range)
		. override_failure_message("with nothing granted the range is the base column")
		. is_equal_approx(TestSupport.BASE_DODGE_RANGE, 0.001)
	)


func test_the_trigger_does_not_match_before_the_pattern_completes_in_history() -> void:
	# A3 in one assertion: the third dodge is the third *event*, so the pattern
	# only completes behind the fourth.
	SkillLedger.apply_grant("player:interp", _widening_skill())

	TestSupport.resolve_dodge(_player)
	TestSupport.resolve_dodge(_player)
	var third := TestSupport.resolve_dodge(_player)

	(
		assert_array(third["skills_fired"])
		. override_failure_message("the in-flight verb must not count toward its own trigger")
		. is_empty()
	)


func test_a_skill_fire_stamps_the_skill_fired_breadcrumb() -> void:
	SkillLedger.apply_grant("player:interp", _widening_skill())
	TestSupport.prime_dodge_burst(_player)
	assert_str(_player.last_skill_fired_id).is_empty()

	TestSupport.resolve_dodge(_player)

	assert_str(_player.last_skill_fired_id).is_equal("skill:test")
	assert_int(_player.last_skill_fired_at_ms).is_greater(0)


func test_a_skill_fire_appends_the_skill_id_to_the_events_skills_fired_field() -> void:
	SkillLedger.apply_grant("player:interp", _widening_skill())
	TestSupport.prime_dodge_burst(_player)
	var before: Dictionary = EventSink.events()[-1]

	var fired := TestSupport.resolve_dodge(_player)

	(
		assert_array(before["skills_fired"])
		. override_failure_message("a resolution that fired nothing carries an empty list")
		. is_empty()
	)
	assert_array(fired["skills_fired"]).contains_exactly(["skill:test"])


func test_an_unresolvable_trigger_never_fires_and_does_not_error() -> void:
	SkillLedger.apply_grant("player:interp", _widening_skill({"trigger": "no_such_motif"}))
	TestSupport.prime_dodge_burst(_player)

	var event := TestSupport.resolve_dodge(_player)

	assert_array(event["skills_fired"]).is_empty()
	assert_str(_player.last_skill_fired_id).is_empty()
	(
		assert_float(_next_dodge_spec().range)
		. override_failure_message("a trigger no catalog resolves folds nothing")
		. is_equal_approx(TestSupport.BASE_DODGE_RANGE, 0.001)
	)


func test_another_actors_skill_is_never_folded_into_this_ones_verb() -> void:
	SkillLedger.apply_grant("player:other", _widening_skill())
	TestSupport.prime_dodge_burst(_player)

	var event := TestSupport.resolve_dodge(_player)

	assert_array(event["skills_fired"]).is_empty()


func test_proficiency_scaling_matches_the_oracle_formula() -> void:
	# `skill_progress.effect_scale_for_proficiency`: 0.6 + (1.0 - 0.6) * (p/100).
	# Asserted on the float `range` column so the reading is the formula itself
	# rather than the integer rounding an integer column also applies.
	var scale := 0.6 + (1.0 - 0.6) * (43.5 / 100.0)
	var skill := _widening_skill(
		{
			"proficiency": 43.5,
			"effects":
			[
				{
					"target": "verb.dodge.range",
					"op": "add",
					"value": 200.0,
					"when": null,
					"duration": "instant",
				}
			],
		}
	)
	SkillLedger.apply_grant("player:interp", skill)
	TestSupport.prime_dodge_burst(_player)

	var interpreted := EffectInterpreter.effective_spec(
		_player,
		"dodge",
		_player.verb_controller.verb_params.get_spec("dodge"),
		TestSupport.make_ctx()
	)

	var folded: VerbSpec = interpreted["spec"]
	(
		assert_float(folded.range)
		. override_failure_message("scale at proficiency 43.5 is %f" % scale)
		. is_equal_approx(TestSupport.BASE_DODGE_RANGE + 200.0 * scale, 0.001)
	)


func test_the_base_spec_is_never_mutated_by_a_fold() -> void:
	SkillLedger.apply_grant("player:interp", _widening_skill())
	TestSupport.prime_dodge_burst(_player)

	TestSupport.resolve_dodge(_player)

	(
		assert_float(_player.verb_controller.verb_params.dodge.range)
		. override_failure_message("the fold must build a copy, not edit the shared resource")
		. is_equal_approx(TestSupport.BASE_DODGE_RANGE, 0.001)
	)


## B3's composition order in one assertion: base -> verb modifier -> skill
## effects (D-VERBMOD). `add` commutes with `add`, but not with `mul`, so the
## order is a real choice — (140 + 30) x 2 is 340, and the 140 x 2 + 30 of the
## other order is 310. Modifier first means a skill's multiplier scales the
## *trained* value.
##
## Driven through `effective_spec` directly rather than through `resolve`, so
## the reading is the composed column itself with no i-frame timing slack in it.
func test_verb_modifier_is_applied_before_a_skills_mul() -> void:
	var skill := _widening_skill(
		{
			"effects":
			[
				{
					"target": "verb.dodge.range",
					"op": "mul",
					"value": 2.0,
					"when": null,
					"duration": "instant",
				}
			],
		}
	)
	SkillLedger.apply_grant("player:interp", skill)
	_player.verb_controller.apply_verb_modifiers({"dodge": {"range": 30.0}})
	TestSupport.prime_dodge_burst(_player)

	var interpreted := EffectInterpreter.effective_spec(
		_player,
		"dodge",
		_player.verb_controller.verb_params.get_spec("dodge"),
		TestSupport.make_ctx()
	)

	var folded: VerbSpec = interpreted["spec"]
	(
		assert_float(folded.range)
		. override_failure_message("a skill's mul scales the trained value, so (140 + 30) x 2")
		. is_equal_approx(340.0, 0.001)
	)


## The other half of the same choice: `set` is an absolute override a proficiency
## offset cannot shift. Modifier last would let an offset silently perturb a
## value the oracle validated as absolute — 100 + 30 is 130, not the 100 set.
func test_a_skills_set_overrides_the_verb_modifier() -> void:
	var skill := _widening_skill(
		{
			"effects":
			[
				{
					"target": "verb.dodge.range",
					"op": "set",
					"value": 100.0,
					"when": null,
					"duration": "instant",
				}
			],
		}
	)
	SkillLedger.apply_grant("player:interp", skill)
	_player.verb_controller.apply_verb_modifiers({"dodge": {"range": 30.0}})
	TestSupport.prime_dodge_burst(_player)

	var interpreted := EffectInterpreter.effective_spec(
		_player,
		"dodge",
		_player.verb_controller.verb_params.get_spec("dodge"),
		TestSupport.make_ctx()
	)

	var folded: VerbSpec = interpreted["spec"]
	(
		assert_float(folded.range)
		. override_failure_message("a set is absolute; the offset underneath it is overwritten")
		. is_equal_approx(100.0, 0.001)
	)


## The gate asks "can this actor afford this verb plus this skill", and the
## verb's real cost now includes its offset. 22 + 85 is 107 and never fires; the
## modified 12 + 85 is 97 and does. `TestSupport.prime_dodge_burst` leaves the
## pool near 78, so it is refilled before the reading — otherwise the check would
## fail for the wrong reason.
func test_the_skill_mana_gate_reads_the_post_modifier_cost() -> void:
	SkillLedger.apply_grant("player:interp", _widening_skill({"costs": {"mana": 85.0}}))
	_player.verb_controller.apply_verb_modifiers({"dodge": {"cost": -10.0}})
	TestSupport.prime_dodge_burst(_player)
	_player.mana_component.reset()

	var interpreted := EffectInterpreter.effective_spec(
		_player,
		"dodge",
		_player.verb_controller.verb_params.get_spec("dodge"),
		TestSupport.make_ctx()
	)

	(
		assert_array(interpreted["fired_skill_ids"])
		. override_failure_message("a cheaper verb leaves room the unmodified cost would not")
		. contains_exactly(["skill:test"])
	)


func test_the_base_spec_is_never_mutated_by_a_verb_modifier() -> void:
	SkillLedger.apply_grant("player:interp", _widening_skill())
	_player.verb_controller.apply_verb_modifiers({"dodge": {"cooldown_turns": 2.0, "cost": -5.0}})
	TestSupport.prime_dodge_burst(_player)

	TestSupport.resolve_dodge(_player)

	(
		assert_int(_player.verb_controller.verb_params.dodge.cooldown_turns)
		. override_failure_message("the modifier layers onto a copy, never onto the authored spec")
		. is_equal(TestSupport.BASE_DODGE_COOLDOWN_TURNS)
	)
	(
		assert_float(_player.verb_controller.verb_params.dodge.cost)
		. override_failure_message("a RunState or DebugLoadout write to the base must survive it")
		. is_equal_approx(TestSupport.BASE_DODGE_COST, 0.001)
	)


func test_an_effect_aimed_at_another_verb_is_not_folded_into_this_one() -> void:
	var skill := _widening_skill(
		{
			"effects":
			[
				{
					"target": "verb.strike.range",
					"op": "add",
					"value": WIDENING,
					"when": null,
					"duration": "instant",
				}
			],
		}
	)
	SkillLedger.apply_grant("player:interp", skill)
	TestSupport.prime_dodge_burst(_player)

	TestSupport.resolve_dodge(_player)

	(
		assert_float(_next_dodge_spec().range)
		. override_failure_message("verb.strike.* has nothing to say about a dodge")
		. is_equal_approx(TestSupport.BASE_DODGE_RANGE, 0.001)
	)


func test_an_effect_whose_when_condition_is_unmet_is_not_folded() -> void:
	var skill := _widening_skill(
		{
			"effects":
			[
				{
					"target": "verb.dodge.range",
					"op": "add",
					"value": WIDENING,
					"when": {"field": "hp_pct", "op": "lt", "value": 25},
					"duration": "instant",
				}
			],
		}
	)
	SkillLedger.apply_grant("player:interp", skill)
	TestSupport.prime_dodge_burst(_player)

	TestSupport.resolve_dodge(_player)

	(
		assert_float(_next_dodge_spec().range)
		. override_failure_message("the player is at full hp, so `when` refuses the effect")
		. is_equal_approx(TestSupport.BASE_DODGE_RANGE, 0.001)
	)


## A `when` on a world field (RFC 0012 B7) reads the world mapping
## `effective_spec` is handed, never the event ctx. The range effect is
## unconditional and the cooldown effect is gated, so one fold shows both that
## the skill still fired and what the gate refused.
func _terrain_gated_skill(when: Dictionary) -> Dictionary:
	return _widening_skill(
		{
			"effects":
			[
				{
					"target": "verb.dodge.range",
					"op": "add",
					"value": WIDENING,
					"when": null,
					"duration": "instant",
				},
				{
					"target": "verb.dodge.cooldown_turns",
					"op": "add",
					"value": 1,
					"when": when,
					"duration": "instant",
				},
			],
		}
	)


## No terrain under the body, so the gated effect is a silent false: nothing
## pushed, nothing printed, and the verb resolves with the skill fired and its
## other effect folded.
func test_a_world_when_with_no_overlay_is_false_and_the_skill_still_resolves() -> void:
	var skill := _terrain_gated_skill(TERRAIN_HEAT)
	assert_bool(SkillLedger.apply_grant("player:interp", skill)).is_true()
	TestSupport.prime_dodge_burst(_player)
	_log = TestSupport.start_log_capture()
	var resolved: Array = []

	await (
		assert_error(func() -> void: resolved.append(TestSupport.resolve_dodge(_player)))
		. is_success()
	)

	assert_array(resolved).has_size(1)
	assert_str(resolved[0]["outcome"]).is_equal("success")
	assert_array(resolved[0]["skills_fired"]).contains_exactly(["skill:test"])
	var interpreted := EffectInterpreter.effective_spec(
		_player,
		"dodge",
		_player.verb_controller.verb_params.get_spec("dodge"),
		TestSupport.make_ctx()
	)
	assert_array(interpreted["fired_skill_ids"]).contains_exactly(["skill:test"])
	var folded: VerbSpec = interpreted["spec"]
	(
		assert_float(folded.range)
		. override_failure_message("the unconditional effect still folds")
		. is_equal_approx(TestSupport.BASE_DODGE_RANGE + WIDENING, 0.001)
	)
	(
		assert_int(folded.cooldown_turns)
		. override_failure_message("terrain is absent, so `terrain eq heat` is false")
		. is_equal(TestSupport.BASE_DODGE_COOLDOWN_TURNS)
	)
	assert_array(_log.matching("terrain")).is_empty()


## `not` over an absent world leaf is plain boolean negation: true.
func test_not_over_an_absent_world_field_folds_the_effect() -> void:
	var skill := _terrain_gated_skill({"not": TERRAIN_HEAT})
	assert_bool(SkillLedger.apply_grant("player:interp", skill)).is_true()
	TestSupport.prime_dodge_burst(_player)

	var event := TestSupport.resolve_dodge(_player)

	assert_array(event["skills_fired"]).contains_exactly(["skill:test"])
	(
		assert_int(_next_dodge_spec().cooldown_turns)
		. override_failure_message("`not terrain eq heat` holds with no terrain")
		. is_equal(TestSupport.BASE_DODGE_COOLDOWN_TURNS + 1)
	)


## The world mapping is the only source a world `when` reads: `terrain` handed
## as the world folds the gated effect, and the same key in the event ctx does
## not.
func test_a_world_when_reads_the_world_and_never_the_event_ctx() -> void:
	var skill := _terrain_gated_skill(TERRAIN_HEAT)
	assert_bool(SkillLedger.apply_grant("player:interp", skill)).is_true()
	TestSupport.prime_dodge_burst(_player)
	var base := _player.verb_controller.verb_params.get_spec("dodge")

	var from_world := EffectInterpreter.effective_spec(
		_player, "dodge", base, TestSupport.make_ctx(), {"terrain": "heat"}
	)
	var from_ctx := EffectInterpreter.effective_spec(
		_player, "dodge", base, TestSupport.make_ctx({"terrain": "heat"})
	)

	(
		assert_int((from_world["spec"] as VerbSpec).cooldown_turns)
		. override_failure_message("terrain in the world satisfies `terrain eq heat`")
		. is_equal(TestSupport.BASE_DODGE_COOLDOWN_TURNS + 1)
	)
	(
		assert_int((from_ctx["spec"] as VerbSpec).cooldown_turns)
		. override_failure_message("a world leaf never reads the event ctx")
		. is_equal(TestSupport.BASE_DODGE_COOLDOWN_TURNS)
	)
	assert_array(from_ctx["fired_skill_ids"]).contains_exactly(["skill:test"])


## The production call reads the terrain under the body (`WorldReader`, RFC 0012
## B10, an RFC 0012 proposal): on a written heat cell the gated `+1` folds, beside
## it nothing does. The ceiling is roomy so the hazard's own ticks stay small.
func test_the_production_fold_reads_the_terrain_under_the_body() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	_player.reparent(arena.actors)
	arena.build_floor(TestSupport.overlay_floor_doc(null))
	var heat_cell := Vector2i(30, 30)
	arena.floor_overlay.write_cells([heat_cell], "heat", 40, FloorOverlay.NO_EXPIRY)
	(
		assert_bool(SkillLedger.apply_grant("player:interp", _terrain_gated_skill(TERRAIN_HEAT)))
		. is_true()
	)
	_player.hp_max = TestSupport.ROOMY_CEILING
	_player.hp = TestSupport.ROOMY_CEILING
	var folded := {}
	for cell: Vector2i in [heat_cell, heat_cell + Vector2i.RIGHT]:
		_player.global_position = TestSupport.cell_center(cell)
		TestSupport.prime_dodge_burst(_player)
		TestSupport.resolve_dodge(_player)
		folded[cell] = _player.verb_controller.cooldown_remaining_turns("dodge") + 1

	assert_int(folded[heat_cell]).is_equal(TestSupport.BASE_DODGE_COOLDOWN_TURNS + 1)
	assert_int(folded[heat_cell + Vector2i.RIGHT]).is_equal(TestSupport.BASE_DODGE_COOLDOWN_TURNS)


func test_insufficient_mana_skips_the_fire_and_verb_resolves_as_if_ungranted() -> void:
	# 22 (the verb's own cost) + 90 is more than the 100-point pool, so this
	# skill can never fire — the verb still resolves, unmodified.
	var skill := _widening_skill({"costs": {"mana": 90.0}})
	SkillLedger.apply_grant("player:interp", skill)
	TestSupport.prime_dodge_burst(_player)

	var event := TestSupport.resolve_dodge(_player)

	assert_array(event["skills_fired"]).is_empty()
	(
		assert_float(_next_dodge_spec().range)
		. override_failure_message("a skill that cannot be paid for folds nothing")
		. is_equal_approx(TestSupport.BASE_DODGE_RANGE, 0.001)
	)
	(
		assert_float(_player.mana_component.current)
		. override_failure_message("only the verb's own cost is spent")
		. is_equal_approx(100.0 - TestSupport.BASE_DODGE_COST, 0.5)
	)
	assert_str(_player.last_skill_mana_gate_fail_id).is_equal("skill:test")
	assert_int(_player.last_skill_mana_gate_fail_at_ms).is_greater(0)


func test_sufficient_mana_spends_both_the_verbs_own_cost_and_the_skills_flat_cost() -> void:
	var skill := _widening_skill({"costs": {"mana": 10.0}})
	SkillLedger.apply_grant("player:interp", skill)
	TestSupport.prime_dodge_burst(_player)

	var event := TestSupport.resolve_dodge(_player)

	assert_array(event["skills_fired"]).contains_exactly(["skill:test"])
	(
		assert_float(_player.mana_component.current)
		. override_failure_message("a fired skill costs its own mana on top of the verb's")
		. is_equal_approx(100.0 - TestSupport.BASE_DODGE_COST - 10.0, 0.5)
	)
	assert_str(_player.last_skill_mana_gate_fail_id).is_empty()


func test_a_skill_with_no_mana_cost_charges_only_the_verb() -> void:
	# `costs: {}` and `costs: {"mana": 0}` are indistinguishable in the schema
	# and must behave identically.
	SkillLedger.apply_grant("player:interp", _widening_skill())
	TestSupport.prime_dodge_burst(_player)

	TestSupport.resolve_dodge(_player)

	assert_float(_player.mana_component.current).is_equal_approx(
		100.0 - TestSupport.BASE_DODGE_COST, 0.5
	)


func test_a_parry_carries_an_empty_skills_fired_list() -> void:
	var attacker: EnemySquare = auto_free(TestSupport.make_enemy("enemy:parry"))
	add_child(attacker)
	_player.blocking = true
	_player.block_press_is_fresh = true

	var event := _player.verb_controller.resolve_parry(attacker)

	assert_array(event["skills_fired"]).is_empty()


## RFC 0012 B9 (an RFC 0012 proposal): a fired skill's `shape` effects on the
## resolved verb ride out under `shapes`, already proficiency-scaled.
func test_shapes_is_empty_when_no_skill_carries_one() -> void:
	assert_bool(SkillLedger.apply_grant("player:interp", _widening_skill())).is_true()
	TestSupport.prime_dodge_burst(_player)

	assert_array(_shapes_for("dodge")).is_equal([])


func test_a_fired_skills_shape_for_this_verb_is_collected_in_ledger_order() -> void:
	TestSupport.prime_dodge_burst(_player)
	var heat := TestSupport.make_shape_effect()
	var chill := TestSupport.make_shape_effect({"damage_type": "chill"})
	assert_bool(TestSupport.grant_to(_player, [heat], "skill:a")).is_true()
	assert_bool(TestSupport.grant_to(_player, [chill], "skill:b")).is_true()
	var strike := TestSupport.make_shape_effect({"verb": "strike"})
	assert_bool(TestSupport.grant_to(_player, [strike], "skill:c")).is_true()

	assert_array(_shapes_for("dodge")).is_equal([heat, chill])


func test_a_shape_on_a_skill_that_did_not_fire_is_not_collected() -> void:
	assert_bool(TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])).is_true()
	# The trigger has not matched: no dodge is in history yet.
	assert_array(_shapes_for("dodge")).is_empty()

	SkillLedger.clear()
	TestSupport.prime_dodge_burst(_player)
	var dear := TestSupport.make_effect_skill(
		[TestSupport.make_shape_effect()], {"id": "skill:dear", "costs": {"mana": 90.0}}
	)
	assert_bool(SkillLedger.apply_grant("player:interp", dear)).is_true()
	# 22 + 90 is more than the pool: the skill mana gate skips it.
	assert_array(_shapes_for("dodge")).is_empty()


## `roundi` rounds half away from zero, so 1 + 0.5 * (4 - 1) = 2.5 is 3.
func test_proficiency_scales_a_shape_toward_its_neutrals_and_rounds() -> void:
	var half := EffectInterpreter.scaled_shape(
		TestSupport.make_shape_effect({"radius": 4, "intensity": 1, "duration_ticks": 700}), 0.5
	)
	assert_int(half["radius"]).is_equal(3)
	assert_int(half["intensity"]).is_equal(1)
	assert_int(half["duration_ticks"]).is_equal(700)
	var longer := EffectInterpreter.scaled_shape(TestSupport.make_shape_effect(), 0.5)
	assert_int(longer["duration_ticks"]).is_equal(1400)

	TestSupport.prime_dodge_burst(_player)
	var novice := TestSupport.make_effect_skill(
		[TestSupport.make_shape_effect()], {"id": "skill:novice", "proficiency": 0}
	)
	assert_bool(SkillLedger.apply_grant("player:interp", novice)).is_true()
	var expected := TestSupport.make_shape_effect(
		{"radius": 4, "intensity": 24, "duration_ticks": 1540}
	)
	assert_array(_shapes_for("dodge")).is_equal([expected])

	SkillLedger.clear()
	assert_bool(TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])).is_true()
	assert_array(_shapes_for("dodge")).is_equal([TestSupport.make_shape_effect()])


func test_a_shape_never_moves_the_spec_or_types_the_strike() -> void:
	TestSupport.prime_dodge_burst(_player)
	var shape := TestSupport.make_shape_effect({"verb": "strike"})
	assert_bool(TestSupport.grant_to(_player, [shape])).is_true()
	var base := _player.verb_controller.verb_params.get_spec("strike")

	var interpreted := EffectInterpreter.effective_spec(_player, "strike", base, {})

	var folded: VerbSpec = interpreted["spec"]
	for field: String in EffectInterpreter.FIELDS:
		assert_float(float(folded.get(field))).is_equal(float(base.get(field)))
	assert_str(interpreted["strike_damage_type"]).is_equal("")
	assert_array(interpreted["shapes"]).is_equal([shape])


func test_the_collected_shape_is_a_copy() -> void:
	TestSupport.prime_dodge_burst(_player)
	assert_bool(TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])).is_true()

	var collected: Dictionary = _shapes_for("dodge")[0]
	collected["radius"] = 12

	var stored: Dictionary = SkillLedger.skills_for("player:interp")[0]["effects"][0]
	assert_int(int(stored["radius"])).is_equal(6)


func test_an_attr_or_resource_effect_never_folds_into_a_verb_spec() -> void:
	TestSupport.prime_dodge_burst(_player)
	var timed := {"when": null, "duration": {"turns": 3}}
	var effects: Array = []
	for target: String in ["attr.dex", "resource.mana.max", "resource.hp.max"]:
		var effect := timed.duplicate()
		effect.merge({"target": target, "op": "add", "value": -3.0})
		effects.append(effect)
	assert_bool(TestSupport.grant_to(_player, effects, "skill:timed")).is_true()
	var base := _player.verb_controller.verb_params.get_spec("dodge")

	var interpreted := EffectInterpreter.effective_spec(_player, "dodge", base, {})

	var folded: VerbSpec = interpreted["spec"]
	for field: String in EffectInterpreter.FIELDS:
		assert_float(float(folded.get(field))).is_equal(float(base.get(field)))
	assert_array(interpreted["fired_skill_ids"]).contains_exactly(["skill:timed"])
	assert_int((interpreted[EffectInterpreter.TIMED_MODIFIERS_KEY] as Array).size()).is_equal(3)


func test_timed_modifiers_is_an_empty_array_for_a_verb_only_skill() -> void:
	assert_bool(SkillLedger.apply_grant("player:interp", _widening_skill())).is_true()
	TestSupport.prime_dodge_burst(_player)

	var interpreted := EffectInterpreter.effective_spec(
		_player, "dodge", _player.verb_controller.verb_params.get_spec("dodge"), {}
	)

	assert_array(interpreted["fired_skill_ids"]).contains_exactly(["skill:test"])
	assert_array(interpreted[EffectInterpreter.TIMED_MODIFIERS_KEY]).is_equal([])


func test_the_result_keys_are_in_order_with_timed_modifiers_sixth() -> void:
	var interpreted := EffectInterpreter.effective_spec(
		_player, "dodge", _player.verb_controller.verb_params.get_spec("dodge"), {}
	)

	(
		assert_array(interpreted.keys())
		. is_equal(
			[
				"spec",
				"skill_mana_cost",
				"fired_skill_ids",
				"strike_damage_type",
				"shapes",
				EffectInterpreter.TIMED_MODIFIERS_KEY,
			]
		)
	)


func _shapes_for(verb: String) -> Array:
	var spec := _player.verb_controller.verb_params.get_spec(verb)
	return EffectInterpreter.effective_spec(_player, verb, spec, TestSupport.make_ctx())["shapes"]


func _submit(events: Array) -> void:
	for event: Dictionary in events:
		assert_bool(EventSink.submit(event)).is_true()


func _turns_of(window: Array) -> Array:
	var turns: Array = []
	for event: Dictionary in window:
		turns.append(int(event[ContractVocabulary.EVENT_ACTOR_TURN_FIELD]))
	return turns


## An event written before `actor_turn` existed: unknown history (D-WALL).
func _unstamped(actor_id: String, verb: String) -> Dictionary:
	var event := PacedEvent.make(1.0, 0, verb, actor_id)
	event[ContractVocabulary.EVENT_ID_FIELD] = "%s-%s-unstamped" % [actor_id, verb]
	event.erase(ContractVocabulary.EVENT_ACTOR_TURN_FIELD)
	return event


## #442: the motif window counts the acting body's own turns back from its
## newest one, never the clock (D-WALL), so it keeps an event exactly N turns
## back and drops the one before it.
func test_the_motif_window_keeps_n_own_turns_and_drops_the_next() -> void:
	var events: Array = []
	for turn in 5:
		events.append(PacedEvent.make(1.0, turn, "dodge", _player.actor_id))
	_submit(events)

	var window := EffectInterpreter._window_for(_player.actor_id, 2)

	assert_array(_turns_of(window)).is_equal([2, 3, 4])


func test_a_zero_turn_motif_window_keeps_only_the_newest_turn() -> void:
	_submit(
		[
			PacedEvent.make(1.0, 0, "dodge", _player.actor_id),
			PacedEvent.make(1.0, 1, "dodge", _player.actor_id),
		]
	)

	assert_array(_turns_of(EffectInterpreter._window_for(_player.actor_id, 0))).is_equal([1])


## `EventSink` is one global ring, so another body's events sit between this
## one's. They are left out and do not end the walk: a turn count means
## something only within one body.
func test_the_motif_window_leaves_out_other_actors_events() -> void:
	_submit(
		[
			PacedEvent.make(1.0, 0, "dodge", _player.actor_id),
			PacedEvent.make(1.0, 40, "strike", "enemy:interp"),
			PacedEvent.make(1.0, 1, "dodge", _player.actor_id),
			PacedEvent.make(1.0, 41, "strike", "enemy:interp"),
			PacedEvent.make(1.0, 2, "dodge", _player.actor_id),
		]
	)

	var window := EffectInterpreter._window_for(_player.actor_id, 3)

	assert_array(_turns_of(window)).is_equal([0, 1, 2])
	for event: Dictionary in window:
		assert_str(str(event[ContractVocabulary.EVENT_ACTOR_FIELD])).is_equal(_player.actor_id)


func test_the_motif_window_anchors_on_the_maximum_actor_turn() -> void:
	_submit(
		[
			PacedEvent.make(1.0, 5, "dodge", _player.actor_id),
			PacedEvent.make(1.0, 9, "dodge", _player.actor_id),
			PacedEvent.make(1.0, 7, "dodge", _player.actor_id),
		]
	)

	assert_array(_turns_of(EffectInterpreter._window_for(_player.actor_id, 3))).is_equal([9, 7])


## A body's event with no `actor_turn` has no place in a turn count, and nothing
## older than it can be placed either, so it ends the walk.
func test_a_middle_unstamped_event_ends_the_motif_window() -> void:
	_submit(
		[
			PacedEvent.make(1.0, 4, "dodge", _player.actor_id),
			_unstamped(_player.actor_id, "dodge"),
			PacedEvent.make(1.0, 5, "dodge", _player.actor_id),
			PacedEvent.make(1.0, 6, "dodge", _player.actor_id),
		]
	)

	var window := EffectInterpreter._window_for(_player.actor_id, 9)

	assert_array(window).has_size(3)
	assert_bool(window[0].has(ContractVocabulary.EVENT_ACTOR_TURN_FIELD)).is_false()
	assert_array(_turns_of([window[1], window[2]])).is_equal([5, 6])


## The #442 defect on the authority: a body at speed 0.5 takes 1400 ticks a
## turn, so its three dodges span 2800 ticks, which the old 2000-tick window
## trimmed to two. Counted in turns, all three are in `dodge_burst`'s window
## and the trigger fires.
func test_a_slow_bodys_three_dodges_all_land_in_the_motif_window() -> void:
	var events: Array = []
	for turn in 3:
		events.append(PacedEvent.make(0.5, turn, "dodge", _player.actor_id))
	_submit(events)
	var motif := MotifCatalog.document_for("dodge_burst")

	var window := EffectInterpreter._window_for(_player.actor_id, MotifMatcher.window_turns(motif))

	assert_array(window).has_size(3)
	assert_int(int(window[-1][ContractVocabulary.EVENT_TICKS_FIELD])).is_equal(2800)
	assert_array(MotifMatcher.evaluate(motif, window)).has_size(3)
