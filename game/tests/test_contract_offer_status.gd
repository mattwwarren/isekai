extends GdUnitTestSuite

## The `offer_status` link frame (RFC 0012 S5): oracle-to-game, naming an offer
## the game asked for, the stage its generation has reached, and optionally the
## oracle's rolling observed latency of finished generations in whole
## milliseconds, from 0 to `ContractLinkChecks.MAX_OFFER_STATUS_LATENCY_MS`. The
## generic `test_link_message_fixtures` sweep in `test_contract_link_message.gd`
## already asserts every fixture's verdict; this suite pins why each pinned
## invalid fixture is refused, and that the game's constants are the schema's.
## It lives apart because `test_contract_loader.gd` once sat at the gdlint line cap.


func test_an_unknown_state_is_refused_naming_the_value() -> void:
	assert_array(_errors("81_offer_status_state_unknown.json")).is_equal(
		["link_message.payload.state: done is not a legal value"]
	)


func test_an_empty_offer_id_is_refused() -> void:
	assert_array(_errors("82_offer_status_offer_id_empty.json")).is_equal(
		["link_message.payload.offer_id: expected a non-empty string"]
	)


func test_a_missing_state_or_offer_id_is_refused_naming_the_key() -> void:
	assert_array(_errors("83_offer_status_state_missing.json")).is_equal(
		["link_message.payload: missing required key state"]
	)
	assert_array(_errors("84_offer_status_offer_id_missing.json")).is_equal(
		["link_message.payload: missing required key offer_id"]
	)


func test_a_negative_latency_is_refused() -> void:
	assert_array(_errors("85_offer_status_latency_negative.json")).is_equal(
		["link_message.payload.latency_ms: below 0.0"]
	)


func test_a_null_or_fractional_latency_is_not_an_integer() -> void:
	(
		assert_array(_errors("86_offer_status_latency_null.json"))
		. override_failure_message("latency_ms is omitted, never null")
		. is_equal(["link_message.payload.latency_ms: expected an integer"])
	)
	assert_array(_errors("87_offer_status_latency_fractional.json")).is_equal(
		["link_message.payload.latency_ms: expected an integer"]
	)


func test_an_unknown_key_is_refused() -> void:
	assert_array(_errors("88_offer_status_unknown_key.json")).is_equal(
		["link_message.payload: unexpected key progress"]
	)


func test_the_latency_ceiling_is_inclusive() -> void:
	assert_array(_errors("89_offer_status_latency_above_ceiling.json")).is_equal(
		["link_message.payload.latency_ms: exceeds 600000"]
	)
	var floor_errors: Array = ContractLoader.validate(
		"link_message", _fixture("valid", "60_offer_status_validating_latency_zero.json")
	)
	assert_array(floor_errors).is_empty()
	var ceiling_errors: Array = ContractLoader.validate(
		"link_message", _fixture("valid", "61_offer_status_latency_at_ceiling.json")
	)
	assert_array(ceiling_errors).is_empty()


func test_the_offer_status_constants() -> void:
	assert_str(ContractLinkChecks.TYPE_OFFER_STATUS).is_equal("offer_status")
	assert_array(ContractLinkChecks.OFFER_STATUS_STATES).is_equal(
		["queued", "thinking", "validating"]
	)
	assert_int(ContractLinkChecks.MAX_OFFER_STATUS_LATENCY_MS).is_equal(600000)


## The game never ships link_message.json, so this reads it from the repo like
## `test_rotation_ops_and_clamp_match_the_schema` does.
func test_the_states_and_the_latency_bounds_match_the_schema() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/link_message.json" % ContractLoader.contract_dir()
	)
	var properties: Dictionary = schema["$defs"]["offer_status"]["properties"]
	assert_array(ContractLinkChecks.OFFER_STATUS_STATES).is_equal(properties["state"]["enum"])
	var latency: Dictionary = properties["latency_ms"]
	assert_int(int(latency["minimum"])).is_equal(0)
	assert_int(int(latency["maximum"])).is_equal(ContractLinkChecks.MAX_OFFER_STATUS_LATENCY_MS)


func _errors(invalid_file_name: String) -> Array:
	return ContractLoader.validate("link_message", _fixture("invalid", invalid_file_name))


func _fixture(kind: String, file_name: String) -> Dictionary:
	var path := "%s/fixtures/link_message/%s/%s" % [ContractLoader.contract_dir(), kind, file_name]
	var doc: Variant = ContractLoader.read_json(path)
	return doc if doc is Dictionary else {}
