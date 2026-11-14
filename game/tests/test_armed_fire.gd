extends GdUnitTestSuite

## Only armed skills fire (RFC 0016 B1, proposal D-ARMED, not yet in
## ARCHITECTURE.md). `EffectInterpreter.effective_spec` reads the body's hand from
## `RunState.armed_hands`: it fires armed skills only, in armed order, and pays
## their mana as a running tally that stops at the first skill the pool cannot
## carry. A body with no hand fires every held skill, in ledger order (R2).

const ACTOR := "player:fire"
const A := "skill:a"
const B := "skill:b"
const C := "skill:c"
const FREE := "skill:free"
const DEAR := 60.0
const CHEAP := 10.0
const RANGE_STEP := 40.0

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = TestSupport.add_player_to_arena(self, _arena, ACTOR)
	_player.global_position = Vector2.ZERO


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _range_effect(value: float) -> Dictionary:
	return EffectSupport.effect("verb.dodge.range", "add", value)


## Grants a full-proficiency skill `skill_id` carrying `effects` and costing
## `mana` (0 for free), asserting the grant landed.
func _grant(skill_id: String, effects: Array, mana := 0.0) -> void:
	var overrides := {"id": skill_id}
	if mana > 0.0:
		overrides["costs"] = {"mana": mana}
	var skill := TestSupport.make_effect_skill(effects, overrides)
	assert_bool(SkillLedger.apply_grant(_player.actor_id, skill)).is_true()


## Primes `dodge_burst` before any skill is held (a priming dodge must fire
## nothing), then forms the body's hand at `level`.
func _prime_and_seed(level: int) -> void:
	TestSupport.prime_dodge_burst(_player)
	_arena.run_state.level = level
	assert_bool(_arena.run_state._seed_armed_for(_player)).is_true()


func _read(verb: String) -> Dictionary:
	var spec := _player.verb_controller.verb_params.get_spec(verb)
	return EffectInterpreter.effective_spec(_player, verb, spec, TestSupport.make_ctx())


## The three-skill costed hand of acceptance 2, armed in ledger order at cap 3.
func _grant_costed_three() -> void:
	_prime_and_seed(6)
	_grant(A, [_range_effect(1.0)], DEAR)
	_grant(B, [_range_effect(2.0)], DEAR)
	_grant(C, [_range_effect(3.0)], CHEAP)
	assert_array(_arena.run_state.armed_hands[ACTOR]).is_equal([A, B, C])
	TestSupport.set_pools(_player, 100.0, 100.0)


# --- acceptance 1 ------------------------------------------------------------


## The third grant at cap 2 is held unarmed. Its trigger matches, but it folds
## nothing, charges nothing and is not reported in the Event's `skills_fired`.
func test_an_unarmed_skill_does_not_fire() -> void:
	_prime_and_seed(1)
	_grant(A, [_range_effect(RANGE_STEP)])
	_grant(B, [_range_effect(RANGE_STEP)])
	_grant(C, [_range_effect(RANGE_STEP)], CHEAP)
	assert_array(_arena.run_state.armed_hands[ACTOR]).is_equal([A, B])
	TestSupport.set_pools(_player, 100.0, 100.0)
	var base := _player.verb_controller.verb_params.get_spec(VerbParams.DODGE)

	var read := _read(VerbParams.DODGE)

	assert_array(read["fired_skill_ids"]).is_equal([A, B])
	assert_float(float(read["skill_mana_cost"])).is_equal(0.0)
	assert_float(read["spec"].range).is_equal_approx(base.range + 2.0 * RANGE_STEP, 0.0001)
	var event := TestSupport.resolve_dodge(_player)
	assert_array(event[ContractVocabulary.EVENT_SKILLS_FIRED_FIELD]).is_equal([A, B])


# --- acceptance 2: the running tally -----------------------------------------


## Pool 100, armed [A 60, B 60, C 10]: A is paid, B cannot be, and C is skipped
## with it although the pool could still carry C alone.
func test_the_first_unpayable_skill_stops_every_later_one() -> void:
	_grant_costed_three()

	var read := _read(VerbParams.DODGE)

	assert_array(read["fired_skill_ids"]).is_equal([A])
	assert_float(float(read["skill_mana_cost"])).is_equal_approx(DEAR, 0.0001)
	assert_str(_player.last_skill_mana_gate_fail_id).is_equal(B)


## The same skills armed [C, A, B]: the armed order, not the ledger's, decides
## who is paid first.
func test_the_armed_order_decides_who_is_paid_first() -> void:
	_grant_costed_three()
	_arena.run_state.armed_hands[ACTOR] = [C, A, B]

	var read := _read(VerbParams.DODGE)

	assert_array(read["fired_skill_ids"]).is_equal([C, A])
	assert_float(float(read["skill_mana_cost"])).is_equal_approx(DEAR + CHEAP, 0.0001)
	assert_str(_player.last_skill_mana_gate_fail_id).is_equal(B)


## A free skill first in order still fires from an empty pool.
func test_a_free_skill_is_never_gated_by_an_empty_pool() -> void:
	_prime_and_seed(1)
	_grant(FREE, [_range_effect(1.0)])
	_grant(A, [_range_effect(2.0)], DEAR)
	TestSupport.set_pools(_player, 100.0, 0.0)

	var read := _read(VerbParams.DODGE)

	assert_array(read["fired_skill_ids"]).is_equal([FREE])
	assert_float(float(read["skill_mana_cost"])).is_equal(0.0)


# --- fold order --------------------------------------------------------------


## Two typed strikes armed in reverse ledger order: the last armed one types it.
func test_the_strike_type_is_the_last_armed_skills() -> void:
	_prime_and_seed(1)
	_grant(A, [EffectSupport.strike_effect("heat")])
	_grant(B, [EffectSupport.strike_effect("chill")])
	_arena.run_state.armed_hands[ACTOR] = [B, A]

	var read := _read(VerbParams.STRIKE)

	assert_array(read["fired_skill_ids"]).is_equal([B, A])
	assert_str(read["strike_damage_type"]).is_equal("heat")


func test_shapes_and_timed_modifiers_follow_the_armed_order() -> void:
	_prime_and_seed(1)
	_grant(A, [TestSupport.make_shape_effect({"radius": 2}), EffectSupport.regen("hp", 5.0, 3)])
	_grant(B, [TestSupport.make_shape_effect({"radius": 3}), EffectSupport.regen("hp", 6.0, 3)])
	_arena.run_state.armed_hands[ACTOR] = [B, A]

	var read := _read(VerbParams.DODGE)

	var radii: Array = []
	for shape: Dictionary in read["shapes"]:
		radii.append(int(shape["radius"]))
	assert_array(radii).is_equal([3, 2])
	var owners: Array = []
	for timed: Dictionary in read[EffectInterpreter.TIMED_MODIFIERS_KEY]:
		owners.append(str(timed[StatModifiers.PREPARED_SKILL_KEY]))
	assert_array(owners).is_equal([B, A])


## Form rows keep ledger order among the fired skills (Adopted Assumption 6), and
## an unarmed chain skill contributes none.
func test_form_rows_come_only_from_fired_skills_in_ledger_order() -> void:
	_prime_and_seed(1)
	_grant(A, [EffectSupport.chain(VerbParams.DODGE, VerbParams.STRIKE, 2)])
	_grant(B, [EffectSupport.chain(VerbParams.DODGE, VerbParams.STRIKE, 3)])
	_grant(C, [EffectSupport.chain(VerbParams.DODGE, VerbParams.STRIKE, 4)])
	_arena.run_state.armed_hands[ACTOR] = [B, A]

	var read := _read(VerbParams.STRIKE)

	assert_array(read["fired_skill_ids"]).is_equal([B, A])
	var windows: Array = []
	for row: Dictionary in LiveForms.fired_effects(
		_player, read["fired_skill_ids"], LiveForms.CHAIN_FORM
	):
		windows.append(int(row["effect"][LiveForms.WINDOW_KEY]))
	assert_array(windows).is_equal([2, 3])
	assert_array(LiveForms.fired_effects(_player, [C], LiveForms.CHAIN_FORM)).has_size(1)
	assert_array(LiveForms.fired_effects(_player, [], LiveForms.CHAIN_FORM)).is_empty()


# --- bodies with no hand (R2) ------------------------------------------------


## In an arena, a body never seeded fires every held skill, past any cap, in
## ledger order, and the tally sums every cost the pool can carry.
func test_a_body_with_no_hand_fires_every_held_skill() -> void:
	TestSupport.prime_dodge_burst(_player)
	_grant(A, [_range_effect(1.0)], DEAR)
	_grant(B, [_range_effect(2.0)], DEAR)
	_grant(C, [_range_effect(3.0)], CHEAP)
	assert_bool(_arena.run_state.armed_hands.has(ACTOR)).is_false()
	TestSupport.set_pools(_player, 100.0, 2.0 * DEAR + CHEAP)

	var read := _read(VerbParams.DODGE)

	assert_array(read["fired_skill_ids"]).is_equal([A, B, C])
	assert_float(float(read["skill_mana_cost"])).is_equal_approx(2.0 * DEAR + CHEAP, 0.0001)


## Outside any arena there is no run to hold a hand at all.
func test_a_body_outside_an_arena_fires_every_held_skill() -> void:
	var bare: PlayerActor = auto_free(TestSupport.make_player("player:bare"))
	add_child(bare)
	TestSupport.prime_dodge_burst(bare)
	for skill_id: String in [A, B, C]:
		assert_bool(TestSupport.grant_to(bare, [_range_effect(1.0)], skill_id)).is_true()
	var spec := bare.verb_controller.verb_params.get_spec(VerbParams.DODGE)

	var read := EffectInterpreter.effective_spec(
		bare, VerbParams.DODGE, spec, TestSupport.make_ctx()
	)

	assert_array(read["fired_skill_ids"]).is_equal([A, B, C])
