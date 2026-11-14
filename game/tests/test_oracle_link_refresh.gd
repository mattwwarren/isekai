extends GdUnitTestSuite

## The inbound `refresh` frame through `OracleLink`: the floor it re-reads, and
## the vitals, verb offsets, attributes and taunts that ride along with it, each relayed as
## its own signal. A hello's taunts stay with the connection tests in
## `test_oracle_link.gd`. Every frame here goes through the peer-factory seam
## against a stub socket: no test opens a real one (R9).

## The `verbs` object of `contract/fixtures/link_message/valid/
## 15_refresh_with_vitals_and_verbs.json`, verbatim — two verbs, four columns
## between them, and negative offsets among them.
const _FIXTURE_VERBS := {
	"dodge": {"cost": -1.5},
	"strike": {"power": 2.25, "cooldown_turns": -1, "range": 0.5},
}
## The `attributes` object of `16_refresh_with_attributes.json`, verbatim.
const _FIXTURE_ATTRIBUTES := {
	ActorAttributes.DEX: 41.5,
	ActorAttributes.STR: 33.0,
	ActorAttributes.WIS: 28.25,
	ActorAttributes.CHA: 52.0,
	ActorAttributes.CON: 19.75,
	ActorAttributes.LCK: 6.0,
}

var _peer: LinkSupport.StubPeer


func before_test() -> void:
	EventSink.clear()
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer


func after_test() -> void:
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_refresh_carrying_vitals_emits_vitals_received() -> void:
	LinkSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.vitals_received.connect(
		func(actor_id: String, vitals: Dictionary) -> void: seen.append([actor_id, vitals])
	)

	_peer.deliver(_vitals_refresh_frame(1, 0, "player:1", 12.5, 4.0, 0.0))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).has_size(1)
	assert_str(seen[0][0]).is_equal("player:1")
	var vitals: Dictionary = seen[0][1]
	assert_float(float(vitals[ContractLinkChecks.HP_MAX_BONUS_FIELD])).is_equal_approx(12.5, 0.001)
	assert_float(float(vitals[ContractLinkChecks.WILL_MAX_BONUS_FIELD])).is_equal_approx(4.0, 0.001)
	assert_float(float(vitals[ContractLinkChecks.MANA_MAX_BONUS_FIELD])).is_equal_approx(0.0, 0.001)


func test_a_refresh_without_vitals_does_not_emit_vitals_received() -> void:
	LinkSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.vitals_received.connect(
		func(_actor_id: String, _vitals: Dictionary) -> void: seen.append(true)
	)

	_peer.deliver({"type": "refresh", "seq": 1, "payload": {"floor": 3}})
	OracleLink.poll(TestSupport.LINK_TICK)

	(
		assert_array(seen)
		. override_failure_message("a floor-only refresh has grown nothing on any body")
		. is_empty()
	)


func test_a_refresh_with_vitals_still_emits_refresh_requested_too() -> void:
	LinkSupport.connect_oracle_link()
	var floors: Array = []
	var vitals_seen: Array = []
	OracleLink.refresh_requested.connect(func(floor: int) -> void: floors.append(floor))
	OracleLink.vitals_received.connect(
		func(_actor_id: String, _vitals: Dictionary) -> void: vitals_seen.append(true)
	)

	_peer.deliver(_vitals_refresh_frame(1, 3, "player:1", 1.0, 2.0, 3.0))
	OracleLink.poll(TestSupport.LINK_TICK)

	(
		assert_array(floors)
		. override_failure_message("vitals ride along with the refresh; they do not replace it")
		. is_equal([3])
	)
	assert_array(vitals_seen).has_size(1)


## Calm is the fourth vital and the only optional one (D-CALM, RFC 0006 S1).
## This node emits the vitals object it was handed, so the test is that calm
## survives the trip through `receive_frame`'s validation untouched.
func test_a_refresh_carrying_calm_emits_it_inside_the_vitals() -> void:
	LinkSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.vitals_received.connect(
		func(_actor_id: String, vitals: Dictionary) -> void: seen.append(vitals)
	)

	_peer.deliver(_vitals_refresh_frame(1, 0, "player:1", 12.5, 4.0, 0.0, {}, true, 7.5))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).has_size(1)
	var vitals: Dictionary = seen[0]
	assert_float(float(vitals[ContractLinkChecks.CALM_BONUS_FIELD])).is_equal_approx(7.5, 0.001)


## The old frame shape, which stays legal: the three pools and no calm at all.
func test_a_refresh_omitting_calm_is_accepted_and_carries_no_calm_key() -> void:
	LinkSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.vitals_received.connect(
		func(_actor_id: String, vitals: Dictionary) -> void: seen.append(vitals)
	)

	_peer.deliver(_vitals_refresh_frame(1, 0, "player:1", 12.5, 4.0, 0.0))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).has_size(1)
	var vitals: Dictionary = seen[0]
	(
		assert_bool(vitals.has(ContractLinkChecks.CALM_BONUS_FIELD))
		. override_failure_message("an omitted calm must not arrive as a figure the game reads")
		. is_false()
	)


## The distinction the default argument exists to keep: an explicit zero is a
## present key, even though it means the same depth as an absent one.
func test_a_refresh_carrying_an_explicit_zero_calm_keeps_the_key() -> void:
	LinkSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.vitals_received.connect(
		func(_actor_id: String, vitals: Dictionary) -> void: seen.append(vitals)
	)

	_peer.deliver(_vitals_refresh_frame(1, 0, "player:1", 12.5, 4.0, 0.0, {}, true, 0.0))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).has_size(1)
	var vitals: Dictionary = seen[0]
	assert_bool(vitals.has(ContractLinkChecks.CALM_BONUS_FIELD)).is_true()
	assert_float(float(vitals[ContractLinkChecks.CALM_BONUS_FIELD])).is_equal_approx(0.0, 0.001)


## The verb offsets the credit engine derived from proficiency (D-VERBMOD, RFC
## 0004 B3). Emitted rather than applied here for the same reason vitals are:
## this node owns the socket, not what is standing on a floor.
func test_a_refresh_carrying_verbs_emits_verbs_received() -> void:
	LinkSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.verbs_received.connect(
		func(actor_id: String, verbs: Dictionary) -> void: seen.append([actor_id, verbs])
	)

	_peer.deliver(_vitals_refresh_frame(1, 0, "player:1", 0.0, 0.0, 0.0, _FIXTURE_VERBS, false))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).has_size(1)
	assert_str(seen[0][0]).is_equal("player:1")
	# Column by column rather than dictionary against dictionary: the frame goes
	# through a real JSON round trip on the way in, and JSON has one number type
	# — the fixture's `30` and `-40` arrive as 30.0 and -40.0. That is the shape
	# the socket really hands over, which is why `apply_verb_modifiers` casts.
	var verbs: Dictionary = seen[0][1]
	assert_array(verbs.keys()).contains_exactly_in_any_order(["dodge", "strike"])
	assert_float(float(verbs["dodge"]["cost"])).is_equal_approx(-1.5, 0.001)
	assert_float(float(verbs["strike"]["power"])).is_equal_approx(2.25, 0.001)
	assert_float(float(verbs["strike"]["cooldown_turns"])).is_equal_approx(-1.0, 0.001)
	assert_float(float(verbs["strike"]["range"])).is_equal_approx(0.5, 0.001)


func test_a_floor_only_refresh_does_not_emit_verbs_received() -> void:
	LinkSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.verbs_received.connect(
		func(_actor_id: String, _verbs: Dictionary) -> void: seen.append(true)
	)

	_peer.deliver({"type": "refresh", "seq": 1, "payload": {"floor": 3}})
	OracleLink.poll(TestSupport.LINK_TICK)

	(
		assert_array(seen)
		. override_failure_message("a floor-only refresh has trained nothing on any body")
		. is_empty()
	)


func test_a_vitals_only_refresh_does_not_emit_verbs_received() -> void:
	LinkSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.verbs_received.connect(
		func(_actor_id: String, _verbs: Dictionary) -> void: seen.append(true)
	)

	_peer.deliver(_vitals_refresh_frame(1, 0, "player:1", 12.5, 4.0, 0.0))
	OracleLink.poll(TestSupport.LINK_TICK)

	(
		assert_array(seen)
		. override_failure_message("the two growth objects are independently optional")
		. is_empty()
	)


func test_fixture_15_emits_vitals_and_verbs_and_refresh_once_each() -> void:
	LinkSupport.connect_oracle_link()
	var floors: Array = []
	var vitals_seen: Array = []
	var verbs_seen: Array = []
	OracleLink.refresh_requested.connect(func(floor: int) -> void: floors.append(floor))
	OracleLink.vitals_received.connect(
		func(_actor_id: String, _vitals: Dictionary) -> void: vitals_seen.append(true)
	)
	OracleLink.verbs_received.connect(
		func(_actor_id: String, _verbs: Dictionary) -> void: verbs_seen.append(true)
	)

	_peer.deliver(_vitals_refresh_frame(11, 3, "player:1", 12.5, 4.0, 0.0, _FIXTURE_VERBS))
	OracleLink.poll(TestSupport.LINK_TICK)

	(
		assert_array(floors)
		. override_failure_message("both growth objects ride along; neither replaces the refresh")
		. is_equal([3])
	)
	assert_array(vitals_seen).has_size(1)
	assert_array(verbs_seen).has_size(1)


## D-VERBS is the fixed thirteen, and `ContractLinkChecks._validate_verb_modifiers`
## already holds the wire to it — so an off-contract verb never reaches a
## subscriber at all, rather than reaching one and being dropped there.
func test_a_refresh_naming_an_unknown_verb_is_rejected_and_emits_nothing() -> void:
	LinkSupport.connect_oracle_link()
	var seen: Array = []
	var floors: Array = []
	OracleLink.refresh_requested.connect(func(floor: int) -> void: floors.append(floor))
	OracleLink.verbs_received.connect(
		func(_actor_id: String, _verbs: Dictionary) -> void: seen.append(true)
	)

	_peer.deliver(
		_vitals_refresh_frame(1, 3, "player:1", 0.0, 0.0, 0.0, {"flurry": {"cost": 1.0}}, false)
	)
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).is_empty()
	(
		assert_array(floors)
		. override_failure_message("a frame the schema refuses is dropped whole, refresh and all")
		. is_empty()
	)


## The live push (`45_refresh_with_taunt.json`). `refresh_requested` still fires
## for a taunt-only refresh — the arena re-reads its floor on every refresh, and a
## re-read that finds nothing new is a no-op (`FloorSpawner.apply_refresh`).
func test_a_refresh_carrying_a_taunt_emits_taunt_received() -> void:
	LinkSupport.connect_oracle_link()
	var seen: Array = []
	var floors: Array = []
	OracleLink.refresh_requested.connect(func(floor: int) -> void: floors.append(floor))
	OracleLink.taunt_received.connect(
		func(actor_id: String, taunt: Dictionary) -> void: seen.append([actor_id, taunt])
	)
	var taunt := LinkSupport.make_taunt("player:1", 5, "Ossery", "Keep walking down.")

	_peer.deliver(LinkSupport.make_taunt_refresh_frame(18, 5, [taunt]))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).has_size(1)
	assert_str(seen[0][0]).is_equal("player:1")
	assert_str(String((seen[0][1] as Dictionary)["boss_name"])).is_equal("Ossery")
	assert_array(floors).is_equal([5])


func test_a_refresh_without_taunts_emits_nothing() -> void:
	LinkSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.taunt_received.connect(
		func(_actor_id: String, _taunt: Dictionary) -> void: seen.append(true)
	)

	_peer.deliver({"type": "refresh", "seq": 1, "payload": {"floor": 3}})
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).is_empty()


## The credit engine's six absolute attributes (D-ATTR, RFC 0012 B2). Emitted
## rather than stored here for the reason vitals are: this node owns the socket,
## not what is standing on a floor.
func test_a_refresh_carrying_attributes_emits_attributes_received() -> void:
	LinkSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.attributes_received.connect(
		func(actor_id: String, attributes: Dictionary) -> void: seen.append([actor_id, attributes])
	)

	_peer.deliver(_attributes_refresh_frame(1, 0, "player:1", _FIXTURE_ATTRIBUTES))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).has_size(1)
	assert_str(seen[0][0]).is_equal("player:1")
	var attributes: Dictionary = seen[0][1]
	assert_array(attributes.keys()).contains_exactly_in_any_order(_FIXTURE_ATTRIBUTES.keys())
	for key: String in _FIXTURE_ATTRIBUTES:
		assert_float(float(attributes[key])).is_equal(float(_FIXTURE_ATTRIBUTES[key]))


func test_a_floor_only_refresh_does_not_emit_attributes_received() -> void:
	LinkSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.attributes_received.connect(
		func(_actor_id: String, _attributes: Dictionary) -> void: seen.append(true)
	)

	_peer.deliver({"type": "refresh", "seq": 1, "payload": {"floor": 3}})
	OracleLink.poll(TestSupport.LINK_TICK)

	(
		assert_array(seen)
		. override_failure_message("a floor-only refresh has derived nothing for any body")
		. is_empty()
	)


func test_a_vitals_only_refresh_does_not_emit_attributes_received() -> void:
	LinkSupport.connect_oracle_link()
	var seen: Array = []
	OracleLink.attributes_received.connect(
		func(_actor_id: String, _attributes: Dictionary) -> void: seen.append(true)
	)

	_peer.deliver(_vitals_refresh_frame(1, 0, "player:1", 12.5, 4.0, 0.0))
	OracleLink.poll(TestSupport.LINK_TICK)

	(
		assert_array(seen)
		. override_failure_message("attributes are optional apart from the other growth")
		. is_empty()
	)


func test_fixture_16_emits_attributes_and_refresh_once_each() -> void:
	LinkSupport.connect_oracle_link()
	var floors: Array = []
	var seen: Array = []
	OracleLink.refresh_requested.connect(func(floor: int) -> void: floors.append(floor))
	OracleLink.attributes_received.connect(
		func(_actor_id: String, _attributes: Dictionary) -> void: seen.append(true)
	)

	_peer.deliver(_attributes_refresh_frame(13, 3, "player:1", _FIXTURE_ATTRIBUTES))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(floors).is_equal([3])
	assert_array(seen).has_size(1)


## `ContractAttributeChecks.validate_attributes` requires all six together, so an
## object missing one never reaches a subscriber: the frame is dropped whole.
func test_a_refresh_with_a_partial_attributes_object_is_rejected_and_emits_nothing() -> void:
	LinkSupport.connect_oracle_link()
	var seen: Array = []
	var floors: Array = []
	OracleLink.refresh_requested.connect(func(floor: int) -> void: floors.append(floor))
	OracleLink.attributes_received.connect(
		func(_actor_id: String, _attributes: Dictionary) -> void: seen.append(true)
	)
	var partial := _FIXTURE_ATTRIBUTES.duplicate()
	partial.erase(ActorAttributes.LCK)

	_peer.deliver(_attributes_refresh_frame(1, 3, "player:1", partial))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(seen).is_empty()
	assert_array(floors).is_empty()


## The schema's `required` list is the contract source for the six keys, and
## `ContractAttributeChecks.validate_attributes` reads `ActorAttributes.ATTRIBUTE_KEYS`,
## so a key added on the contract side fails here instead of drifting. The game
## never ships link_message.json, so this reads it from the contract root the way
## `test_the_states_and_the_latency_bounds_match_the_schema` does.
func test_the_attribute_keys_match_the_schemas_required_set() -> void:
	var schema: Variant = ContractLoader.read_json(
		"%s/schema/link_message.json" % ContractLoader.contract_dir()
	)
	var required: Array = schema["$defs"][ContractLinkChecks.ATTRIBUTES_FIELD]["required"]

	assert_array(required).is_not_empty()
	assert_array(ActorAttributes.ATTRIBUTE_KEYS).contains_exactly_in_any_order(required)


## Field names verbatim from `contract/fixtures/link_message/valid/
## 15_refresh_with_vitals_and_verbs.json`, which is what the schema validates
## every inbound frame against on the way through `receive_frame`.
##
## `verbs` and `include_vitals` trail the vitals arguments so every positional
## caller above stays byte-identical: a non-empty `verbs` adds the object the
## fixture carries beside the vitals, and `include_vitals = false` drops the
## vitals to leave a verbs-only frame. `actor` stays either way — the schema's
## `dependentRequired` needs it for both.
##
## `calm` trails them all and defaults to `null`, which means *omit the key* —
## never `0.0`. The two are the same depth but not the same frame, so a test
## about an omitted calm must not be able to become a test about a zero one by
## accident; passing `0.0` is a real argument and puts a present `0.0` on the wire.
func _vitals_refresh_frame(
	seq: int,
	floor: int,
	actor_id: String,
	hp_bonus: float,
	will_bonus: float,
	mana_bonus: float,
	verbs: Dictionary = {},
	include_vitals: bool = true,
	calm: Variant = null
) -> Dictionary:
	var payload := {"floor": floor, "actor": actor_id}
	if include_vitals:
		payload["vitals"] = LinkSupport.make_vitals(hp_bonus, will_bonus, mana_bonus, calm)
	if not verbs.is_empty():
		payload["verbs"] = verbs
	return {"type": "refresh", "seq": seq, "payload": payload}


## `16_refresh_with_attributes.json`'s shape: `actor` beside `attributes`, which
## the schema's `dependentRequired` needs, and nothing else.
func _attributes_refresh_frame(
	seq: int, floor: int, actor_id: String, attributes: Dictionary
) -> Dictionary:
	var payload := {
		"floor": floor,
		"actor": actor_id,
		ContractLinkChecks.ATTRIBUTES_FIELD: attributes,
	}
	return {"type": "refresh", "seq": seq, "payload": payload}
