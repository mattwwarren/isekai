extends GdUnitTestSuite

## The hold aim carry (RFC 0016 B3, proposal D-HOLD). `Hold.requested` reads only a literal
## `true`; every other value is "not held", the `Infusion.chosen_type` convention.


func test_the_aim_key_is_hold() -> void:
	assert_str(Hold.AIM_KEY).is_equal("hold")


func test_aim_for_held_is_the_fragment_and_unheld_is_empty() -> void:
	assert_dict(Hold.aim_for(true)).is_equal({"hold": true})
	assert_dict(Hold.aim_for(false)).is_equal({})


func test_a_literal_true_is_requested() -> void:
	assert_bool(Hold.requested({"hold": true})).is_true()


func test_malformed_or_absent_values_are_not_requested() -> void:
	for aim: Dictionary in [
		{"hold": 1},
		{"hold": "true"},
		{"hold": ["x"]},
		{"hold": null},
		{"hold": false},
		{},
	]:
		assert_bool(Hold.requested(aim)).is_false()
