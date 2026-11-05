extends GdUnitTestSuite

# A plain strike reads the gap curve (RFC 0013 B1, D-OPPOSE, an RFC 0013 proposal
# not yet in ARCHITECTURE.md). A landed blow's HP damage is the folded power,
# times the block column, times `2 * gap(attacker str, target con)` through the
# contract's opposition table, times `1 - resist` if typed. The factor is exactly
# 1.0 when the two attributes are equal, which is every body that holds no
# attributes (a missing key reads neutral), so those bodies deal what they dealt
# before. Everything here runs on the authority inside `VerbController.resolve`
# (D-AUTH), so the suite drives `resolve` directly.

const GAP_PX := 20.0
const HP := 1000.0
const BASE_STRIKE_POWER := 12.0
const TYPED_ID := "skill:typed"
const UNTYPED_KEYS := [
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
const DAMAGE_TYPE := "damage_type"
const RESIST_APPLIED := "resist_applied"
const EXACT := 1e-9

var _player: PlayerActor
var _enemy: EnemySquare


## No arena: out of combat a verb costs no mana (D-MANA) and nothing gates turns,
## so the numbers below are the fold, the gap and the resistance alone.
func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_player = auto_free(TestSupport.make_player("player:opp"))
	add_child(_player)
	_enemy = auto_free(TestSupport.make_enemy("enemy:opp"))
	add_child(_enemy)
	_player.global_position = Vector2.ZERO
	TestSupport.place_at_edge_gap(_enemy, _player, GAP_PX)
	_player.hp_max = HP
	_player.hp = HP
	_reset_enemy()


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


# --- Attack.gap_multiplier: the pure formula ---------------------------------


func test_equal_attributes_multiply_by_exactly_one() -> void:
	for value: float in [0.0, 37.5, 50.0, 100.0]:
		assert_float(Attack.gap_multiplier(value, value)).is_equal(1.0)


func test_the_multiplier_is_twice_the_shared_gap_vectors() -> void:
	var doc := ContractFixtures.gap_curve_vectors(self)
	var tolerance: float = doc["tolerance"]
	var rows: Array = doc["vectors"]
	assert_array(rows).is_not_empty()
	for row: Dictionary in rows:
		(
			assert_float(Attack.gap_multiplier(float(row["actor"]), float(row["opposition"])))
			. override_failure_message("row %s" % row)
			. is_equal_approx(2.0 * float(row["gap"]), 2.0 * tolerance)
		)


func test_the_multiplier_stays_inside_zero_and_two() -> void:
	for attacker in range(0, 101, 5):
		for target in range(0, 101, 5):
			var multiplier := Attack.gap_multiplier(float(attacker), float(target))
			assert_float(multiplier).is_greater(0.0)
			assert_float(multiplier).is_less(2.0)


func test_a_pair_and_its_reverse_sum_to_two() -> void:
	for pair: Array in [[75.0, 25.0], [0.0, 100.0], [49.0, 51.0], [10.0, 10.0]]:
		var forward := Attack.gap_multiplier(pair[0], pair[1])
		var backward := Attack.gap_multiplier(pair[1], pair[0])
		assert_float(forward + backward).is_equal(2.0)


# --- StrikeSwing.opposition_multiplier: the table read -----------------------


func test_an_empty_table_is_a_no_op() -> void:
	_player.attributes = {"str": 90.0}
	_enemy.attributes = {"con": 10.0}

	assert_float(StrikeSwing.opposition_multiplier_in({}, _player, _enemy)).is_equal(1.0)


func test_the_row_is_read_from_the_table_not_restated() -> void:
	_player.attributes = {"str": 75.0}
	_enemy.attributes = {"dex": 25.0, "con": 100.0}
	var before: Dictionary = ContractLoader.opposition().duplicate()

	var multiplier := StrikeSwing.opposition_multiplier_in({"str": "dex"}, _player, _enemy)

	assert_float(multiplier).is_equal_approx(Attack.gap_multiplier(75.0, 25.0), EXACT)
	assert_dict(ContractLoader.opposition()).is_equal(before)


func test_the_default_reads_the_contracts_table() -> void:
	_player.attributes = {"str": 80.0}
	_enemy.attributes = {"con": 30.0}

	assert_float(StrikeSwing.opposition_multiplier(_player, _enemy)).is_equal(
		StrikeSwing.opposition_multiplier_in(ContractLoader.opposition(), _player, _enemy)
	)
	assert_float(StrikeSwing.opposition_multiplier(_player, _enemy)).is_greater(1.0)


# --- A full strike through resolve -------------------------------------------


## The acceptance pin: a body that holds no attributes strikes as it always did,
## typed or not, and its Event is unchanged.
func test_a_body_without_attributes_behaves_exactly_as_today() -> void:
	_player.attributes = {}
	_enemy.attributes = {}

	var event := _strike()

	assert_float(HP - _enemy.hp).is_equal(BASE_STRIKE_POWER)
	assert_array(event.keys()).is_equal(UNTYPED_KEYS)
	assert_array(ContractLoader.validate("event", event)).is_empty()
	assert_float(_typed_damage({"heat": 0.5})).is_equal(6.0)
	assert_float(_typed_damage({"heat": -0.5})).is_equal(18.0)


func test_partial_stores_without_str_or_con_behave_exactly_as_today() -> void:
	_player.attributes = {"dex": 90.0, "wis": 10.0}
	_enemy.attributes = {"dex": 5.0, "cha": 99.0}

	_strike()

	assert_float(HP - _enemy.hp).is_equal(BASE_STRIKE_POWER)


func test_a_strong_striker_against_a_frail_target_deals_more() -> void:
	_player.attributes = {"str": 75.0}
	_enemy.attributes = {"con": 25.0}

	_strike()

	var expected := BASE_STRIKE_POWER * 2.0 * GapCurve.gap(75.0, 25.0)
	assert_float(HP - _enemy.hp).is_equal_approx(expected, EXACT)
	assert_float(HP - _enemy.hp).is_equal_approx(21.139, 1e-3)


func test_a_weak_striker_against_a_hardy_target_deals_less() -> void:
	_player.attributes = {"str": 25.0}
	_enemy.attributes = {"con": 75.0}

	_strike()

	var expected := BASE_STRIKE_POWER * 2.0 * GapCurve.gap(25.0, 75.0)
	assert_float(HP - _enemy.hp).is_equal_approx(expected, EXACT)
	assert_float(HP - _enemy.hp).is_less(BASE_STRIKE_POWER)


func test_only_str_and_con_are_read() -> void:
	_player.attributes = {"con": 100.0, "dex": 100.0}
	_enemy.attributes = {"str": 0.0, "dex": 0.0}

	_strike()

	assert_float(HP - _enemy.hp).is_equal(BASE_STRIKE_POWER)


func test_a_missing_key_reads_neutral() -> void:
	_player.attributes = {"str": 75.0}
	_enemy.attributes = {}

	_strike()

	var expected := BASE_STRIKE_POWER * 2.0 * GapCurve.gap(75.0, ActorAttributes.NEUTRAL)
	assert_float(HP - _enemy.hp).is_equal_approx(expected, EXACT)


func test_opposition_and_resistance_compose() -> void:
	_player.attributes = {"str": 75.0}
	_enemy.attributes = {"con": 25.0}
	var factor := BASE_STRIKE_POWER * 2.0 * GapCurve.gap(75.0, 25.0)

	assert_float(_typed_damage({"heat": 0.5})).is_equal_approx(factor * 0.5, EXACT)
	assert_float(_typed_damage({"heat": -0.5})).is_equal_approx(factor * 1.5, EXACT)

	var event := _typed_event({"heat": 0.5})
	assert_float(event[RESIST_APPLIED]).is_equal(0.5)
	assert_array(event.keys()).is_equal(UNTYPED_KEYS + [DAMAGE_TYPE, RESIST_APPLIED])
	assert_array(ContractLoader.validate("event", event)).is_empty()


func test_a_block_and_the_gap_both_scale_the_blow() -> void:
	_player.attributes = {"str": 75.0}
	_enemy.attributes = {"con": 25.0}
	_enemy.blocking = true
	_enemy.block_press_is_fresh = false
	var column := _enemy.verb_controller.modified_spec(VerbParams.BLOCK).power

	_strike()

	var expected := BASE_STRIKE_POWER * column * 2.0 * GapCurve.gap(75.0, 25.0)
	assert_float(HP - _enemy.hp).is_equal_approx(expected, EXACT)


func test_a_dodged_strike_reads_no_attribute_and_deals_nothing() -> void:
	_player.attributes = {"str": 100.0}
	_enemy.attributes = {"con": 0.0}
	_enemy.open_iframes()

	var event := _strike()

	assert_str(event["outcome"]).is_equal("fail")
	assert_float(_enemy.hp).is_equal(HP)


func test_a_hostile_strike_reads_the_hostiles_str_against_the_players_con() -> void:
	_enemy.attributes = {"str": 100.0}
	_player.attributes = {"con": 0.0}
	var power: float = _enemy.verb_controller.verb_params.get_spec("strike").power

	_enemy.verb_controller.resolve("strike", {"target": _player, "shape": ""})

	var expected := power * 2.0 * GapCurve.gap(100.0, 0.0)
	assert_float(HP - _player.hp).is_equal_approx(expected, EXACT)
	assert_float(HP - _player.hp).is_greater(power)


func test_a_timed_str_modifier_moves_the_gap() -> void:
	_player.attributes = {}
	_enemy.attributes = {}
	_player.stat_modifiers = [
		{"skill": "skill:x", "effect": 0, "target": "attr.str", "delta": 25.0, "until_turn": 9}
	]

	_strike()

	var expected := BASE_STRIKE_POWER * 2.0 * GapCurve.gap(75.0, 50.0)
	assert_float(HP - _enemy.hp).is_equal_approx(expected, EXACT)


func test_the_deal_door_and_hazards_read_no_attribute() -> void:
	_enemy.attributes = {"con": 0.0}

	StrikeSwing.deal(_enemy, 10.0, "k", "", "")

	assert_float(HP - _enemy.hp).is_equal(10.0)
	assert_float(HazardTick.damage_for(60, {}, "")).is_equal_approx(
		HazardTick.HAZARD_BASE_DAMAGE * GapCurve.gap(60.0, ActorAttributes.NEUTRAL), EXACT
	)


## D-AUTH: a peer that is not the authority resolves nothing.
func test_a_non_authority_strike_request_changes_nothing() -> void:
	_player.attributes = {"str": 100.0}
	_enemy.attributes = {"con": 0.0}
	_player.set_multiplayer_authority(2)

	_player.verb_controller.request_verb("strike", {"target": _enemy})

	assert_float(_enemy.hp).is_equal(HP)
	assert_array(EventSink.events()).is_empty()


# --- helpers ------------------------------------------------------------------


## A fresh, unguarded, full-health target in reach, with nothing in its table.
func _reset_enemy() -> void:
	_enemy.hp_max = HP
	_enemy.hp = HP
	_enemy.resist = {}
	_enemy.exhaustion_component.current = 0.0
	_enemy.blocking = false
	_enemy.block_press_is_fresh = false
	_enemy.close_iframes()
	_enemy.height_layer = HeightLayer.GROUND
	_enemy.stat_modifiers = []
	TestSupport.place_at_edge_gap(_enemy, _player, GAP_PX)


## Primes the trigger, then strikes the enemy with the cooldown and pool cleared.
## Priming always runs: a typed skill's trigger window is the actor's already
## submitted history, and an untyped case grants no skill so none fires.
func _strike() -> Dictionary:
	TestSupport.prime_dodge_burst(_player)
	_player.cooldowns.clear()
	_player.mana_component.reset()
	return _player.verb_controller.resolve("strike", {"target": _enemy})


## `verb.strike.power` multiplied by 1.0, so the fold is the identity and the
## strike differs from its untyped twin by its type alone.
func _typed_strike_effect(damage_type: String) -> Dictionary:
	return {
		"target": "verb.strike.power",
		"op": "mul",
		"value": 1.0,
		"when": null,
		"duration": "instant",
		"damage_type": damage_type,
	}


## One heat strike against a freshly reset enemy holding `resist`. Grants first,
## then `_strike` primes, so the skill fires; the Event names it, so a missed
## prime fails here instead of reading untyped.
func _typed_event(resist: Dictionary) -> Dictionary:
	SkillLedger.clear()
	_reset_enemy()
	assert_bool(TestSupport.grant_to(_player, [_typed_strike_effect("heat")], TYPED_ID)).is_true()
	_enemy.resist = resist
	var event := _strike()
	assert_array(event["skills_fired"]).contains_exactly([TYPED_ID])
	return event


func _typed_damage(resist: Dictionary) -> float:
	_typed_event(resist)
	return HP - _enemy.hp
