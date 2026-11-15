extends GdUnitTestSuite

## `hello.capabilities` (RFC 0012 proposal, #739): what each side of the link can
## read, an optional, never-null array of the closed enum `$defs/capability` —
## exactly `shape_effect`, `world_shaped`, `mined_motif` (#781),
## `skill_proficiency` (#784), `grant_report` (#786), `offer_entries` (RFC 0015
## S4), `offer_upgrade` (RFC 0017 S1) and `skill_xp` (RFC 0017 A2) — with at
## least one member and no repeat. The game lists `shape_effect`, `mined_motif`,
## `skill_proficiency`, `grant_report` and `offer_entries` (#1015, B6 #985
## renders the entries), and not yet `offer_upgrade` (B1 renders an upgrade
## candidate and lists it) or `skill_xp` (B1, #1066, reads a refresh's skill XP
## and lists it); the oracle lists `world_shaped`. The
## generic sweep in `test_contract_link_message.gd` already asserts every
## fixture's verdict; this suite pins why each invalid fixture is refused, with
## one message per case, and that the game's constants are the schema's.


func test_the_hellos_advertising_capabilities_are_accepted() -> void:
	(
		ContractFixtures
		. assert_named_fixtures(
			self,
			"valid",
			[
				"65_hello_with_capabilities.json",
				"66_hello_with_oracle_capabilities.json",
				"67_hello_with_both_capabilities.json",
				"69_hello_with_game_capabilities.json",
				"74_hello_with_game_capabilities_proficiency.json",
				"76_hello_with_game_capabilities_grant_report.json",
				"137_hello_with_game_capabilities_offer_entries.json",
				"170_hello_with_game_capabilities_offer_upgrade.json",
				"194_hello_with_game_capabilities_skill_xp.json",
			],
			true
		)
	)


func test_a_null_capabilities_is_refused() -> void:
	(
		assert_array(_errors("98_hello_capabilities_null.json"))
		. override_failure_message("capabilities is omitted, never null")
		. is_equal(["link_message.payload.capabilities: capabilities_null"])
	)


func test_a_bare_string_is_not_a_list() -> void:
	assert_array(_errors("101_hello_capabilities_not_a_list.json")).is_equal(
		["link_message.payload.capabilities: capabilities_not_a_list"]
	)


func test_an_empty_list_is_refused() -> void:
	(
		assert_array(_errors("102_hello_capabilities_empty.json"))
		. override_failure_message("absent is the only way to advertise nothing")
		. is_equal(["link_message.payload.capabilities: capabilities_empty"])
	)


func test_an_unknown_member_is_refused_naming_it() -> void:
	assert_array(_errors("99_hello_capabilities_unknown_member.json")).is_equal(
		["link_message.payload.capabilities: capability_unknown (telepathy)"]
	)
	assert_array(_errors("103_hello_capabilities_member_not_a_string.json")).is_equal(
		["link_message.payload.capabilities: capability_unknown (7)"]
	)
	assert_array(_errors("107_hello_capabilities_misspelt_member.json")).is_equal(
		["link_message.payload.capabilities: capability_unknown (mined_motifs)"]
	)
	assert_array(_errors("116_hello_capabilities_misspelt_skill_proficiency.json")).is_equal(
		["link_message.payload.capabilities: capability_unknown (skill_proficiencies)"]
	)
	assert_array(_errors("164_hello_capabilities_misspelt_offer_entries.json")).is_equal(
		["link_message.payload.capabilities: capability_unknown (offer_entry)"]
	)
	assert_array(_errors("176_hello_capabilities_misspelt_offer_upgrade.json")).is_equal(
		["link_message.payload.capabilities: capability_unknown (offer_upgrades)"]
	)
	assert_array(_errors("198_hello_capabilities_misspelt_skill_xp.json")).is_equal(
		["link_message.payload.capabilities: capability_unknown (skill_xps)"]
	)


func test_a_repeated_member_is_refused_naming_it() -> void:
	assert_array(_errors("100_hello_capabilities_duplicate.json")).is_equal(
		["link_message.payload.capabilities: capability_duplicate (shape_effect)"]
	)


func test_capabilities_belongs_to_hello_only() -> void:
	assert_array(_errors("104_ack_capabilities_unknown_key.json")).is_equal(
		["link_message.payload: unexpected key capabilities"]
	)


func test_an_unknown_member_is_reported_before_a_repeat() -> void:
	var frame := ContractFixtures.link_message_fixture(
		self, "valid", "65_hello_with_capabilities.json"
	)
	frame["payload"]["capabilities"] = ["telepathy", "telepathy"]

	assert_array(ContractLoader.validate("link_message", frame)).is_equal(
		["link_message.payload.capabilities: capability_unknown (telepathy)"]
	)


## The game never ships link_message.json, so this reads it from the repo like
## `test_contract_offer_status.gd` does.
func test_the_capabilities_match_the_schema() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/link_message.json" % ContractLoader.contract_dir()
	)
	var enum_members: Array = schema["$defs"]["capability"]["enum"]
	assert_array(ContractLinkChecks.LINK_CAPABILITIES).is_equal(enum_members)
	assert_array(ContractLinkChecks.LINK_CAPABILITIES).is_equal(
		[
			"shape_effect",
			"world_shaped",
			"mined_motif",
			"skill_proficiency",
			"grant_report",
			"offer_entries",
			"offer_upgrade",
			"skill_xp"
		]
	)
	var field: Dictionary = schema["$defs"]["hello"]["properties"]["capabilities"]
	assert_int(int(field["minItems"])).is_equal(1)
	assert_bool(field["uniqueItems"]).is_true()
	for member: String in LinkCapabilities.ADVERTISED:
		assert_array(enum_members).contains([member])
	for frame_type: String in LinkCapabilities.REQUIRES:
		assert_array(ContractLinkChecks.LINK_MESSAGE_TYPES).contains([frame_type])
		assert_array(enum_members).contains([LinkCapabilities.REQUIRES[frame_type]])


## `grant_report` (#786) is declared and gated by nothing: it says what the
## game sends, and an oracle that predates it refuses the whole hello.
## `offer_entries` is validated by the game and advertised since B6 (#985)
## renders evolve and fuse entries (#1015); it is a reader, so no `REQUIRES` line.
func test_the_game_reads_shapes_mined_motifs_and_proficiency_and_gates_world_shaped() -> void:
	(
		assert_array(LinkCapabilities.ADVERTISED)
		. is_equal(
			[
				ContractLinkChecks.CAPABILITY_SHAPE_EFFECT,
				ContractLinkChecks.CAPABILITY_MINED_MOTIF,
				ContractLinkChecks.CAPABILITY_SKILL_PROFICIENCY,
				ContractLinkChecks.CAPABILITY_GRANT_REPORT,
				ContractLinkChecks.CAPABILITY_OFFER_ENTRIES,
				ContractLinkChecks.CAPABILITY_OFFER_UPGRADE,
				ContractLinkChecks.CAPABILITY_SKILL_XP,
			]
		)
	)
	assert_array(LinkCapabilities.ADVERTISED).contains(
		[ContractLinkChecks.CAPABILITY_OFFER_ENTRIES]
	)
	assert_array(LinkCapabilities.new().hello_field()).contains(
		[ContractLinkChecks.CAPABILITY_OFFER_ENTRIES]
	)
	# B1 (#1066) renders an upgrade candidate, so it lists the reader (RFC 0017).
	assert_array(LinkCapabilities.ADVERTISED).contains(
		[ContractLinkChecks.CAPABILITY_OFFER_UPGRADE]
	)
	assert_array(LinkCapabilities.new().hello_field()).contains(
		[ContractLinkChecks.CAPABILITY_OFFER_UPGRADE]
	)
	# B1 (#1066) reads a refresh's skill_xp, so it lists the reader (RFC 0017).
	assert_array(LinkCapabilities.ADVERTISED).contains([ContractLinkChecks.CAPABILITY_SKILL_XP])
	assert_array(LinkCapabilities.new().hello_field()).contains(
		[ContractLinkChecks.CAPABILITY_SKILL_XP]
	)
	# The order is fixture 194's: the build lists exactly what that frame lists.
	var listed := ContractFixtures.link_message_fixture(
		self, "valid", "194_hello_with_game_capabilities_skill_xp.json"
	)
	assert_array(LinkCapabilities.new().hello_field()).is_equal(listed["payload"]["capabilities"])
	assert_bool(LinkCapabilities.new().reports_grants()).is_true()
	assert_dict(LinkCapabilities.REQUIRES).is_equal(
		{ContractLinkChecks.TYPE_WORLD_SHAPED: ContractLinkChecks.CAPABILITY_WORLD_SHAPED}
	)


func _errors(invalid_file_name: String) -> Array:
	return ContractLoader.validate(
		"link_message", ContractFixtures.link_message_fixture(self, "invalid", invalid_file_name)
	)
