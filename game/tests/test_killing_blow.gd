extends GdUnitTestSuite

# RFC 0013 B2 (#799, D-OVERKILL): the one place a killing blow's overkill, verb
# and damage type are measured. Pure statics, so no arena: the formula, its
# floor, the verb fallback and the keys a death frame gains from it.

const EPSILON := 0.000001


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_an_exact_kill_is_one() -> void:
	assert_float(KillingBlow.measure(10.0, 10.0).overkill).is_equal_approx(1.0, EPSILON)


func test_a_large_overkill_is_damage_over_hp_before() -> void:
	assert_float(KillingBlow.measure(45.0, 10.0).overkill).is_equal_approx(4.5, EPSILON)
	assert_float(KillingBlow.measure(30.0, 10.0).overkill).is_equal_approx(3.0, EPSILON)


## A blow that did not empty the bar never reaches the death edge, but the
## formula still holds its floor, and a body with no HP before the blow (which
## cannot be divided by) reads as an exact kill.
func test_overkill_is_never_below_one() -> void:
	assert_float(KillingBlow.measure(5.0, 10.0).overkill).is_equal(KillingBlow.MIN_OVERKILL)
	assert_float(KillingBlow.measure(5.0, 0.0).overkill).is_equal(KillingBlow.MIN_OVERKILL)
	assert_float(KillingBlow.measure(5.0, -3.0).overkill).is_equal(KillingBlow.MIN_OVERKILL)


func test_a_typed_blow_carries_its_type() -> void:
	var blow := KillingBlow.measure(30.0, 10.0, VerbParams.STRIKE, "heat")

	assert_str(blow.damage_type).is_equal("heat")
	assert_str(blow.verb).is_equal(VerbParams.STRIKE)


func test_report_fields_omit_an_empty_damage_type() -> void:
	var untyped := KillingBlow.measure(30.0, 10.0, VerbParams.STRIKE).report_fields()
	var typed := KillingBlow.measure(30.0, 10.0, VerbParams.STRIKE, "heat").report_fields()

	assert_array(untyped.keys()).is_equal(
		[ContractVocabulary.OVERKILL_FIELD, ContractVocabulary.EVENT_VERB_FIELD]
	)
	(
		assert_array(typed.keys())
		. is_equal(
			[
				ContractVocabulary.OVERKILL_FIELD,
				ContractVocabulary.EVENT_VERB_FIELD,
				ContractVocabulary.DAMAGE_TYPE_FIELD,
			]
		)
	)
	assert_float(float(typed[ContractVocabulary.OVERKILL_FIELD])).is_equal_approx(3.0, EPSILON)
	assert_str(str(typed[ContractVocabulary.EVENT_VERB_FIELD])).is_equal(VerbParams.STRIKE)
	assert_str(str(typed[ContractVocabulary.DAMAGE_TYPE_FIELD])).is_equal("heat")


## A hazard has no verb, and the contract needs one of the thirteen.
func test_an_empty_verb_falls_back_to_strike() -> void:
	assert_str(KillingBlow.measure(10.0, 10.0, "").verb).is_equal(KillingBlow.DEFAULT_VERB)
	assert_str(KillingBlow.DEFAULT_VERB).is_equal(VerbParams.STRIKE)


func test_unmeasured_is_the_exact_untyped_default() -> void:
	var blow := KillingBlow.unmeasured()

	assert_float(blow.overkill).is_equal(1.0)
	assert_str(blow.verb).is_equal(VerbParams.STRIKE)
	assert_str(blow.damage_type).is_empty()
	assert_bool(blow.report_fields().has(ContractVocabulary.DAMAGE_TYPE_FIELD)).is_false()


func test_every_verb_the_game_sends_is_in_the_contract_enum() -> void:
	var payload := {"actor": "enemy:1", "floor": 1, "killer": "player:1", "t_ms": 0}
	payload.merge(KillingBlow.measure(10.0, 10.0).report_fields())

	assert_array(ContractLoader.validate("death", payload)).is_empty()
	(
		assert_array(
			ContractLoader.validate(
				"death", payload.merged(KillingBlow.unmeasured().report_fields())
			)
		)
		. is_empty()
	)
