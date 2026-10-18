extends GdUnitTestSuite

# The refresh frame's `attributes` on the game side (RFC 0012 B2, D-ATTR): the
# authority stores the frame's six absolute values on the body it names, a frame
# without them leaves the store alone, and `PlayerActor.wis` reads and writes
# that same store, so the frame and a direct `wis` write never hold two
# values. Every frame goes through the peer-factory seam against a stub socket.
#
# `_connect_link`, `_fixture` and `_deliver` are private copies of
# `test_body_slots.gd`'s, kept here deliberately; their promotion into
# `link_support.gd` is owed to #721.

## Fixture 16's own actor, so the recorded frame lands on this suite's body.
const ACTOR := "player:1"
const VALID_DIR := "%s/fixtures/link_message/valid/%s"
const ATTRIBUTES_FIXTURE := "16_refresh_with_attributes.json"
## Fixture 16's six values, verbatim.
const FIXTURE_ATTRIBUTES := {
	ActorAttributes.DEX: 41.5,
	ActorAttributes.STR: 33.0,
	ActorAttributes.WIS: 28.25,
	ActorAttributes.CHA: 52.0,
	ActorAttributes.CON: 19.75,
	ActorAttributes.LCK: 6.0,
}
## A second frame's values, every one of them moved.
const NEWER_ATTRIBUTES := {
	ActorAttributes.DEX: 12.0,
	ActorAttributes.STR: 64.5,
	ActorAttributes.WIS: 90.0,
	ActorAttributes.CHA: 3.25,
	ActorAttributes.CON: 77.0,
	ActorAttributes.LCK: 41.0,
}
## Fixture 16's floor is 3; the arena stands on 0, so its refresh re-reads nothing.
const FRAME_FLOOR := 3

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare
var _peer: LinkSupport.StubPeer


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_peer = LinkSupport.StubPeer.new()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player(ACTOR))
	_arena.actors.add_child(_player, true)
	_enemy = auto_free(TestSupport.make_enemy())
	_arena.actors.add_child(_enemy, true)
	_player.global_position = Vector2.ZERO
	_enemy.global_position = Vector2(60.0, 0.0)


func after_test() -> void:
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_fresh_player_reads_the_neutral_wis() -> void:
	assert_float(_player.wis).is_equal(ActorAttributes.NEUTRAL)
	assert_float(_player.wis).is_equal(50.0)
	(
		assert_dict(_player.attributes)
		. override_failure_message("no frame has arrived, so nothing is stored")
		. is_empty()
	)


func test_a_refresh_frame_sets_the_actors_attributes_to_the_frames_values() -> void:
	_connect_link()

	_deliver(_fixture(VALID_DIR, ATTRIBUTES_FIXTURE))

	_assert_attributes(_player, FIXTURE_ATTRIBUTES)


func test_a_frame_without_attributes_leaves_the_prior_values() -> void:
	_connect_link()
	_deliver(_fixture(VALID_DIR, ATTRIBUTES_FIXTURE))

	_deliver(_refresh_frame(14, FRAME_FLOOR))
	_deliver(
		_refresh_frame(
			15,
			FRAME_FLOOR,
			{
				"actor": ACTOR,
				"vitals": {"hp_max_bonus": 1.0, "will_max_bonus": 2.0, "mana_max_bonus": 3.0},
			}
		)
	)

	_assert_attributes(_player, FIXTURE_ATTRIBUTES)


func test_a_newer_frame_replaces_the_values() -> void:
	_connect_link()
	_deliver(_fixture(VALID_DIR, ATTRIBUTES_FIXTURE))

	_deliver(
		_refresh_frame(
			14, FRAME_FLOOR, {"actor": ACTOR, ContractLinkChecks.ATTRIBUTES_FIELD: NEWER_ATTRIBUTES}
		)
	)

	_assert_attributes(_player, NEWER_ATTRIBUTES)


## D-ATTR: the frame is absolute, and the `wis` setter writes the same store, so
## the next frame overwrites a direct write.
func test_there_is_one_wis_the_frame_and_the_setter_write_the_same_store() -> void:
	_connect_link()
	_deliver(_fixture(VALID_DIR, ATTRIBUTES_FIXTURE))
	assert_float(_player.wis).is_equal(28.25)

	_player.wis = 70.0
	assert_float(float(_player.attributes[ActorAttributes.WIS])).is_equal(70.0)

	_deliver(
		_refresh_frame(
			14, FRAME_FLOOR, {"actor": ACTOR, ContractLinkChecks.ATTRIBUTES_FIELD: NEWER_ATTRIBUTES}
		)
	)
	assert_float(_player.wis).is_equal(float(NEWER_ATTRIBUTES[ActorAttributes.WIS]))


## The convention at `verb_controller.gd:83-85`: a synchronizer watches the
## property, not the Dictionary behind it, so a write replaces the dictionary.
func test_setting_wis_reassigns_the_store_rather_than_editing_it() -> void:
	_player.attributes = FIXTURE_ATTRIBUTES.duplicate()
	var before := _player.attributes

	_player.wis = 70.0

	(
		assert_float(float(before.get(ActorAttributes.WIS, -1.0)))
		. override_failure_message("the old dictionary was edited in place")
		. is_equal(28.25)
	)
	assert_float(float(_player.attributes[ActorAttributes.WIS])).is_equal(70.0)


## #723: the guard on the survival arm must not suppress the offline write, where
## no multiplayer peer exists. The networked cases pin the client side.
func test_a_survival_level_up_still_raises_the_maxima_offline() -> void:
	assert_bool(ActorAttributes.is_replica(_player)).is_false()
	var hp_max_before := _player.hp_max
	var max_mana_before := _player.mana_component.mana_params.max_mana
	_player.hp = 10.0

	_arena.run_state.upgrade_levels["second_wind"] = 1
	_arena.run_state.apply_to_player(_player)

	assert_float(_player.hp_max).is_equal_approx(hp_max_before + 20.0, 0.0001)
	var max_mana := _player.mana_component.mana_params.max_mana
	assert_float(max_mana).is_equal_approx(max_mana_before + 15.0, 0.0001)
	assert_float(_player.hp).is_equal_approx(30.0, 0.0001)
	assert_float(_player.mana_component.current).is_equal_approx(max_mana, 0.0001)


## The Silver Tongue level-up retired its `wis` bump (#743): the social arm
## touches only the local verb specs, and the attribute store stays as the frame
## left it.
func test_a_social_level_up_raises_power_and_lowers_cost_and_leaves_wis_alone() -> void:
	_connect_link()
	_deliver(_fixture(VALID_DIR, ATTRIBUTES_FIXTURE))
	var power_before := {}
	var cost_before := {}
	for verb: String in VerbController.SOCIAL_VERBS:
		power_before[verb] = _spec(verb).power
		cost_before[verb] = _spec(verb).cost
	var store := _player.attributes.duplicate()

	_arena.run_state.upgrade_levels[RunState.SILVER_TONGUE_UPGRADE_ID] = 1
	_arena.run_state.apply_to_player(_player)

	for verb: String in VerbController.SOCIAL_VERBS:
		(
			assert_float(_spec(verb).power)
			. override_failure_message("%s power did not rise by 5" % verb)
			. is_equal_approx(float(power_before[verb]) + 5.0, 0.0001)
		)
		(
			assert_float(_spec(verb).cost)
			. override_failure_message("%s cost did not fall by 1" % verb)
			. is_equal_approx(maxf(0.0, float(cost_before[verb]) - 1.0), 0.0001)
		)
	assert_dict(_player.attributes).is_equal(store)
	assert_float(_player.wis).is_equal(28.25)


func test_a_wis_write_before_any_frame_leaves_a_partial_store_that_reads_neutral() -> void:
	_player.wis = 54.0

	assert_dict(_player.attributes).is_equal({ActorAttributes.WIS: 54.0})
	assert_float(ActorAttributes.value(_player.attributes, ActorAttributes.DEX)).is_equal(50.0)


## The route `test_social_verbs.gd`'s wis-defence test takes: a hostile resolves
## the verb against the player, and the will lost is read back.
func test_social_will_damage_reads_the_frames_wis() -> void:
	_connect_link()
	_deliver(_fixture(VALID_DIR, ATTRIBUTES_FIXTURE))
	var spec := _spec("intimidate")
	var divisor := _player.verb_controller.social_params.wis_divisor
	_enemy.mana_component.reset()
	_enemy.cooldowns.clear()
	_player.will = _player.will_max
	_player.disposition = 0.0

	_enemy.verb_controller.resolve("intimidate", {"target": _player})

	var expected := spec.power * maxf(0.0, 1.0 - 28.25 / divisor)
	(
		assert_float(_player.will_max - _player.will)
		. override_failure_message("social damage did not read the frame's wis")
		. is_equal_approx(expected, 0.001)
	)


func test_a_frame_for_an_unhosted_body_changes_nothing() -> void:
	_connect_link()

	_deliver(
		_refresh_frame(
			13,
			FRAME_FLOOR,
			{"actor": "player:stranger", ContractLinkChecks.ATTRIBUTES_FIELD: FIXTURE_ATTRIBUTES},
		)
	)

	assert_dict(_player.attributes).is_empty()
	assert_float(_player.wis).is_equal(ActorAttributes.NEUTRAL)


func test_value_falls_back_to_neutral_per_key() -> void:
	var store := {ActorAttributes.WIS: 12.5}

	assert_float(ActorAttributes.value(store, ActorAttributes.WIS)).is_equal(12.5)
	assert_float(ActorAttributes.value(store, ActorAttributes.DEX)).is_equal(50.0)
	assert_float(ActorAttributes.value({}, ActorAttributes.LCK)).is_equal(50.0)


## The governing table (RFC 0012 B9, an RFC 0012 proposal) is a port of the
## oracle's `domain/credit.py` `GOVERNING_VERBS`, pinned here as literals so a
## drift on this side is loud. Nothing fixture-shares it with the oracle.
func test_governing_verbs_is_the_oracles_table_as_literals() -> void:
	(
		assert_dict(ActorAttributes.GOVERNING_VERBS)
		. is_equal(
			{
				"dex": ["dodge", "jump", "sneak", "parry"],
				"str": ["strike", "block", "sprint"],
				"wis": ["observe", "crouch", "deceive"],
				"cha": ["persuade", "intimidate", "deceive", "soothe"],
			}
		)
	)


func test_the_table_covers_all_thirteen_verbs() -> void:
	var covered: Array = []
	for attribute: String in ActorAttributes.GOVERNING_VERBS:
		for verb: String in ActorAttributes.GOVERNING_VERBS[attribute]:
			if not covered.has(verb):
				covered.append(verb)
	covered.sort()
	var verbs: Array = ContractLoader.verbs().duplicate()
	verbs.sort()

	assert_array(covered).is_equal(verbs)
	assert_array(ActorAttributes.governing_attributes("deceive")).is_equal(["wis", "cha"])
	assert_array(ActorAttributes.GOVERNING_VERBS.keys()).is_equal(["dex", "str", "wis", "cha"])


func test_governing_value_is_the_mean_of_every_governing_attribute() -> void:
	var store := {"dex": 72.0, "str": 10.0}

	assert_float(ActorAttributes.governing_value(store, "dodge")).is_equal(72.0)
	assert_float(ActorAttributes.governing_value({"wis": 80, "cha": 30}, "deceive")).is_equal(55.0)


func test_an_absent_key_reads_neutral() -> void:
	assert_float(ActorAttributes.governing_value({}, "dodge")).is_equal(50.0)
	assert_float(ActorAttributes.governing_value({"cha": 90.0}, "deceive")).is_equal(70.0)
	assert_float(ActorAttributes.governing_value({"dex": 99.0}, "fly")).is_equal(
		ActorAttributes.NEUTRAL
	)


## RFC 0012 B6: with no timed modifier live, the effective read is the stored one.
func test_effective_reads_the_stored_value_when_nothing_modifies_it() -> void:
	_player.attributes = {"dex": 41.5}

	assert_float(ActorAttributes.effective(_player, "dex")).is_equal(41.5)
	assert_float(ActorAttributes.effective(_player, "str")).is_equal(50.0)


func test_effective_is_the_base_plus_the_live_delta_clamped_to_the_scale() -> void:
	_player.attributes = {"str": 33.0, "dex": 41.5}
	_player.stat_modifiers = [_modifier("str", -3.0)]

	assert_float(ActorAttributes.effective(_player, "str")).is_equal(30.0)
	assert_float(ActorAttributes.effective(_player, "dex")).is_equal(41.5)
	_player.stat_modifiers = [_modifier("str", 80.0)]
	assert_float(ActorAttributes.effective(_player, "str")).is_equal(100.0)


## Byte-identical for an unmodified body: the same float operations in the same
## order as `governing_value`, over all thirteen verbs and one outside them.
func test_governing_effective_equals_governing_value_for_an_unmodified_actor() -> void:
	_player.attributes = FIXTURE_ATTRIBUTES.duplicate()
	var verbs: Array = ContractLoader.verbs().duplicate()
	verbs.append("fly")
	assert_bool(verbs.has("deceive")).is_true()

	for verb: String in verbs:
		(
			assert_float(ActorAttributes.governing_effective(_player, verb))
			. override_failure_message(verb)
			. is_equal(ActorAttributes.governing_value(_player.attributes, verb))
		)
	assert_float(ActorAttributes.governing_effective(_player, "fly")).is_equal(
		ActorAttributes.NEUTRAL
	)


func test_governing_effective_reads_a_modified_wis_beside_the_stored_cha() -> void:
	_player.attributes = {"wis": 80.0, "cha": 30.0}
	_player.stat_modifiers = [_modifier("wis", -10.0)]

	assert_float(ActorAttributes.governing_effective(_player, "deceive")).is_equal(50.0)
	assert_float(ActorAttributes.governing_value(_player.attributes, "deceive")).is_equal(55.0)


## One live timed entry on `attr.<key>`, as `StatModifiers.apply` stores it.
func _modifier(key: String, delta: float) -> Dictionary:
	return {
		"skill": "skill:x", "effect": 0, "target": "attr.%s" % key, "delta": delta, "until_turn": 9
	}


## All six values, each read back as a float: the frame went through a real
## JSON round trip on the way in, and JSON has one number type.
func _assert_attributes(actor: Actor, expected: Dictionary) -> void:
	assert_array(actor.attributes.keys()).contains_exactly_in_any_order(expected.keys())
	for key: String in expected:
		(
			assert_float(float(actor.attributes.get(key, -1.0)))
			. override_failure_message("attribute %s" % key)
			. is_equal(float(expected[key]))
		)


func _connect_link() -> void:
	OracleLink.peer_factory = func() -> Variant: return _peer
	LinkSupport.connect_oracle_link()


## A refresh for `floor`, with whatever else `extra` carries in its payload.
func _refresh_frame(seq: int, floor: int, extra := {}) -> Dictionary:
	var payload := {"floor": floor}
	payload.merge(extra)
	return {"type": "refresh", "seq": seq, "payload": payload}


func _fixture(dir_format: String, file_name: String) -> Dictionary:
	var doc: Variant = ContractLoader.read_json(
		dir_format % [ContractLoader.contract_dir(), file_name]
	)
	assert_bool(doc is Dictionary).override_failure_message("unreadable %s" % file_name).is_true()
	return doc if doc is Dictionary else {}


func _deliver(frame: Dictionary) -> void:
	_peer.deliver(frame)
	OracleLink.poll(TestSupport.LINK_TICK)


func _spec(verb: String) -> VerbSpec:
	return _player.verb_controller.verb_params.get_spec(verb)
