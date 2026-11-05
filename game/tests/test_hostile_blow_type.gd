extends GdUnitTestSuite

# A hostile's typed blow (RFC 0014 B5; D-BLOWTYPE is not yet in ARCHITECTURE.md).
# A hostile spawn may carry `blow_type`, stored on its `EnemySquare` by
# `ActorAttributes.apply_spawn_block`, and `VerbController._resolve` uses it as the
# strike's type when no skill supplied one. The blow then takes the existing typed
# path (`StrikeSwing.resolve` and `deal`, B4 and B1): the Event carries the type,
# a landed blow attaches the rider, and a downing blow names its type in the death
# frame. Everything here runs on the authority inside `resolve` (D-AUTH), so the
# suite drives `resolve` directly, with the hostile as the attacker and the player
# as the target: the direction `test_typed_strikes.gd` and `test_blow_rider.gd` do
# not cover.
#
# The player has no `resist` table, so a typed hostile's damage to it is its
# untyped twin's, bit for bit; only the stamp and the rider differ. Both bodies are
# attribute-less, so the opposition gap is exactly 1.0. The helpers are private on
# purpose: `test_support.gd` is at its line ceiling.

const GAP_PX := 20.0
const HP := 1000.0
const APPROX := 1e-9
const SKILL_ID := "skill:test:heat"
const DOWNER_ID := "enemy:downer"

var _player: PlayerActor
var _enemy: EnemySquare
var _arena: Arena
var _deaths: Array = []


func _untyped_event_keys() -> Array:
	var keys := TestSupport.make_event().keys()
	keys.insert(keys.size() - 1, ContractVocabulary.EVENT_SKILLS_FIRED_FIELD)
	return keys


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_deaths = []
	_player = auto_free(TestSupport.make_player("player:hostile-blow"))
	add_child(_player)
	_enemy = auto_free(TestSupport.make_enemy("enemy:hostile-blow"))
	add_child(_enemy)
	_player.global_position = Vector2.ZERO
	_reset_player()


func after_test() -> void:
	if _arena != null and EventSink.death_submitted.is_connected(_record_death):
		EventSink.death_submitted.disconnect(_record_death)
	_arena = null
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


# --- the stamp and the damage --------------------------------------------------


func test_a_typed_hostiles_landed_heat_blow_stamps_type_and_zero_resist() -> void:
	_enemy.blow_type = "heat"

	var event := _hit()

	assert_str(str(event["outcome"])).is_equal("success")
	assert_str(str(event[ContractVocabulary.DAMAGE_TYPE_FIELD])).is_equal("heat")
	assert_float(float(event[ContractVocabulary.EVENT_RESIST_APPLIED_FIELD])).is_equal(0.0)
	assert_array(event.keys()).is_equal(
		(
			_untyped_event_keys()
			+ [ContractVocabulary.DAMAGE_TYPE_FIELD, ContractVocabulary.EVENT_RESIST_APPLIED_FIELD]
		)
	)
	assert_array(ContractLoader.validate("event", event)).is_empty()


func test_a_typed_hostiles_damage_equals_its_untyped_twin_to_the_bit() -> void:
	_enemy.blow_type = "heat"
	_hit()
	var typed_damage := HP - _player.hp
	_reset_player()
	_enemy.blow_type = ""
	_hit()
	var untyped_damage := HP - _player.hp

	assert_float(typed_damage).is_greater(0.0)
	assert_float(typed_damage).is_equal(untyped_damage)
	assert_dict(_player.resist).is_empty()


# --- the rider -----------------------------------------------------------------


func test_a_heat_blow_attaches_rider_heat_on_con_to_the_player() -> void:
	_enemy.blow_type = "heat"

	_hit()

	assert_array(_player.stat_modifiers).has_size(1)
	var entry: Dictionary = _player.stat_modifiers[0]
	assert_str(str(entry["skill"])).is_equal(BlowRider.RIDER_SKILL_PREFIX + "heat")
	assert_str(str(entry["target"])).is_equal(StatModifiers.ATTR_PREFIX + "con")
	assert_float(float(entry["delta"])).is_equal(-3.0)
	assert_float(ActorAttributes.effective(_player, "con")).is_less(50.0)


## The block column's power, not a hardcoded figure, scales the rider.
func test_a_blocked_hostile_blow_attaches_a_weaker_rider() -> void:
	_enemy.blow_type = "heat"
	_player.blocking = true
	_player.block_press_is_fresh = false
	var block_power := _player.verb_controller.modified_spec(VerbParams.BLOCK).power

	_hit()

	assert_array(_player.stat_modifiers).has_size(1)
	var delta := float(_player.stat_modifiers[0]["delta"])
	assert_float(delta).is_equal_approx(-(3.0 * block_power), APPROX)
	assert_float(delta).is_greater(-3.0)


func test_a_dodged_missed_gated_or_parried_hostile_blow_attaches_nothing() -> void:
	for outcome: String in ["dodge", "jump", "crouch", "gate", "parry"]:
		_reset_player()
		_enemy.blow_type = "heat"
		var aim := {}
		match outcome:
			"dodge":
				_player.open_iframes()
			"jump":
				_player.height_layer = HeightLayer.AIRBORNE
				aim = {"shape": Attack.SHAPE_SWEEP}
			"crouch":
				_player.height_layer = HeightLayer.CROUCHED
				aim = {"shape": Attack.SHAPE_SWING}
			"gate":
				TestSupport.place_at_edge_gap(_enemy, _player, 500.0)
			"parry":
				_player.blocking = true
				_player.block_press_is_fresh = true

		var event := _hit(aim)

		assert_str(str(event["outcome"])).override_failure_message(outcome).is_equal("fail")
		assert_float(_player.hp).override_failure_message(outcome).is_equal(HP)
		assert_array(_player.stat_modifiers).override_failure_message(outcome).is_empty()
		assert_int(_player.next_at).override_failure_message(outcome).is_equal(0)


func test_dark_and_light_blow_types_are_inert() -> void:
	for blow_type: String in ["dark", "light"]:
		_reset_player()
		_enemy.blow_type = blow_type

		var event := _hit()

		assert_str(str(event["outcome"])).override_failure_message(blow_type).is_equal("success")
		(
			assert_bool(event.has(ContractVocabulary.DAMAGE_TYPE_FIELD))
			. override_failure_message(blow_type)
			. is_false()
		)
		(
			assert_bool(event.has(ContractVocabulary.EVENT_RESIST_APPLIED_FIELD))
			. override_failure_message(blow_type)
			. is_false()
		)
		assert_array(event.keys()).override_failure_message(blow_type).is_equal(
			_untyped_event_keys()
		)
		assert_array(_player.stat_modifiers).override_failure_message(blow_type).is_empty()


## B3 (#948): shock's rider is a delay, and a player takes none (#959 designs it),
## so the blow is typed and attaches nothing, and the target's place in the turn
## order is not touched.
func test_a_shock_blow_types_the_event_but_attaches_nothing_to_a_player() -> void:
	_enemy.blow_type = "shock"

	var event := _hit()

	assert_str(str(event[ContractVocabulary.DAMAGE_TYPE_FIELD])).is_equal("shock")
	assert_float(_player.hp).is_less(HP)
	assert_array(_player.stat_modifiers).is_empty()
	assert_int(_player.next_at).is_equal(0)


# --- the untyped hostile and the guards ----------------------------------------


func test_an_untyped_spawns_blow_is_byte_identical() -> void:
	# A default-initialised hostile and one holding an explicit "", each fresh (a
	# verb history or an id counter would otherwise differ), identical but for the
	# actor's own name and the id minted from it.
	var first := _hit()
	var first_damage := HP - _player.hp
	_reset_player()
	_enemy.global_position = Vector2(5000.0, 0.0)
	var twin: EnemySquare = auto_free(TestSupport.make_enemy("enemy:twin"))
	add_child(twin)
	twin.blow_type = ""
	TestSupport.place_at_edge_gap(twin, _player, GAP_PX)
	twin.cooldowns.clear()
	twin.mana_component.reset()
	var second := twin.verb_controller.resolve("strike", {"target": _player})

	assert_array(first.keys()).is_equal(_untyped_event_keys())
	assert_array(second.keys()).is_equal(_untyped_event_keys())
	for event: Dictionary in [first, second]:
		event.erase("id")
		event.erase("actor")
	assert_str(JSON.stringify(second, "", true)).is_equal(JSON.stringify(first, "", true))
	assert_float(first_damage).is_equal(_enemy.verb_controller.verb_params.get_spec("strike").power)
	assert_float(HP - _player.hp).is_equal(first_damage)
	assert_array(_player.stat_modifiers).is_empty()


## `StrikeSwing.stamp` runs on every verb, so only the `verb == "strike"` guard
## keeps a typed hostile's other verbs untyped.
func test_a_non_strike_verb_of_a_typed_hostile_is_not_stamped() -> void:
	_enemy.blow_type = "heat"
	_enemy.cooldowns.clear()
	_enemy.mana_component.reset()

	var event := _enemy.verb_controller.resolve(VerbParams.DODGE, {})

	assert_str(str(event["verb"])).is_equal(VerbParams.DODGE)
	assert_bool(event.has(ContractVocabulary.DAMAGE_TYPE_FIELD)).is_false()
	assert_array(event.keys()).is_equal(_untyped_event_keys())


## Only the boss holds a skill that applies among the hostiles
## (`EffectInterpreter.may_apply_skills`, #922: an `enemy:` id, a miniboss's
## included, holds none), so the boss's id is the one a hostile can carry a
## skill under. No oracle spawn gives a boss a `blow_type`; the rule under test
## is the `strike_type.is_empty()` guard, whatever body reaches it.
func test_a_skill_derived_type_wins_over_blow_type() -> void:
	var boss: EnemySquare = auto_free(TestSupport.make_enemy(FloorSpawner.BOSS_ACTOR_ID))
	add_child(boss)
	TestSupport.place_at_edge_gap(boss, _player, GAP_PX)
	_enemy.global_position = Vector2(5000.0, 0.0)
	var skill := (
		TestSupport
		. make_effect_skill(
			[
				{
					"target": "verb.strike.power",
					"op": "mul",
					"value": 1.0,
					"when": null,
					"duration": "instant",
					"damage_type": "heat",
				}
			],
			{"id": SKILL_ID}
		)
	)
	assert_bool(SkillLedger.apply_grant(boss.actor_id, skill)).is_true()
	TestSupport.prime_dodge_burst(boss)
	boss.blow_type = "chill"
	boss.cooldowns.clear()
	boss.mana_component.reset()

	var event := boss.verb_controller.resolve("strike", {"target": _player})

	assert_array(event["skills_fired"]).contains_exactly([SKILL_ID])
	assert_str(str(event[ContractVocabulary.DAMAGE_TYPE_FIELD])).is_equal("heat")
	assert_array(_player.stat_modifiers).has_size(1)
	assert_str(str(_player.stat_modifiers[0]["skill"])).is_equal(
		BlowRider.RIDER_SKILL_PREFIX + "heat"
	)


## #892: a soothed body can still strike, and the type is not gated on disposition.
func test_a_soothed_typed_hostile_that_strikes_keeps_its_type() -> void:
	_enemy.blow_type = "heat"
	_enemy.disposition = 0.5
	assert_str(_enemy.disposition_kind()).is_not_equal(Actor.DISPOSITION_HOSTILE)

	var event := _hit()

	assert_str(str(event["outcome"])).is_equal("success")
	assert_str(str(event[ContractVocabulary.DAMAGE_TYPE_FIELD])).is_equal("heat")


# --- the death frame -----------------------------------------------------------


func test_a_downing_typed_blow_names_its_type_in_the_death_frame() -> void:
	var frame := _down_the_player_with("heat")

	assert_str(str(frame.get(ContractVocabulary.DAMAGE_TYPE_FIELD, ""))).is_equal("heat")
	assert_str(str(frame.get("verb", ""))).is_equal(VerbParams.STRIKE)
	assert_str(str(frame.get("killer", ""))).is_equal(DOWNER_ID)
	assert_array(ContractLoader.validate("death", frame)).is_empty()


func test_the_untyped_twin_death_frame_carries_no_damage_type_key() -> void:
	var frame := _down_the_player_with("")

	assert_bool(frame.has(ContractVocabulary.DAMAGE_TYPE_FIELD)).is_false()
	assert_str(str(frame.get("verb", ""))).is_equal(VerbParams.STRIKE)
	assert_str(str(frame.get("killer", ""))).is_equal(DOWNER_ID)
	assert_array(ContractLoader.validate("death", frame)).is_empty()


# --- the spawn block -----------------------------------------------------------


func test_apply_spawn_block_sets_blow_type_on_an_enemy_square() -> void:
	var enemy: EnemySquare = auto_free(TestSupport.make_enemy("enemy:block"))
	assert_str(enemy.blow_type).is_empty()

	ActorAttributes.apply_spawn_block(enemy, {})
	assert_str(enemy.blow_type).is_empty()
	ActorAttributes.apply_spawn_block(enemy, {"hp_max": 10})
	assert_str(enemy.blow_type).is_empty()
	ActorAttributes.apply_spawn_block(enemy, {"blow_type": "heat"})
	assert_str(enemy.blow_type).is_equal("heat")
	# Stored raw: `Attack.engine_type` neutralises it at read time, not the field.
	ActorAttributes.apply_spawn_block(enemy, {"blow_type": "dark"})
	assert_str(enemy.blow_type).is_equal("dark")
	# A carrier without the key never resets what a body holds.
	ActorAttributes.apply_spawn_block(enemy, {})
	assert_str(enemy.blow_type).is_equal("dark")


func test_apply_spawn_block_ignores_blow_type_on_a_non_enemy_square() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player("player:ignored"))

	ActorAttributes.apply_spawn_block(player, {"blow_type": "heat"})

	assert_bool("blow_type" in player).is_false()
	assert_dict(player.resist).is_empty()


## D-AUTH: a client copy never resolves a blow, so it never holds the type.
func test_a_replica_never_writes_blow_type() -> void:
	var side := _replica_side()
	var replica: EnemySquare = auto_free(TestSupport.make_enemy("enemy:replica"))
	(side["root"] as Node).add_child(replica)
	assert_bool(ActorAttributes.is_replica(replica)).is_true()

	ActorAttributes.apply_spawn_block(replica, {"blow_type": "heat"})

	assert_str(replica.blow_type).is_empty()
	(side["root"] as Node).remove_child(replica)
	_free_replica_side(side)


# --- helpers -------------------------------------------------------------------


## A fresh, unguarded, full-health, attribute-less player in reach, holding
## nothing, with its clock at its start.
func _reset_player() -> void:
	_player.hp_max = HP
	_player.hp = HP
	_player.attributes = {}
	_player.resist = {}
	_player.stat_modifiers = []
	_player.blocking = false
	_player.block_press_is_fresh = false
	_player.close_iframes()
	_player.height_layer = HeightLayer.GROUND
	_player.next_at = 0
	_player.turns_taken = 0
	_enemy.blow_type = ""
	TestSupport.place_at_edge_gap(_enemy, _player, GAP_PX)


## The hostile strikes the player with its cooldowns and pool cleared, so the gate
## refuses only what a case sets up to refuse.
func _hit(aim_extra: Dictionary = {}) -> Dictionary:
	_enemy.cooldowns.clear()
	_enemy.mana_component.reset()
	var aim := {"target": _player}
	for key in aim_extra:
		aim[key] = aim_extra[key]
	return _enemy.verb_controller.resolve("strike", aim)


## The one death frame a hostile's downing blow leads to: an arena, a player on 5
## HP and a hostile of type `blow_type` that strikes it, then the downed player
## lets go. `{}` when there was not exactly one frame.
func _down_the_player_with(blow_type: String) -> Dictionary:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.floor_index = 2
	EventSink.death_submitted.connect(_record_death)
	var player := TestSupport.add_player_to_arena(self, _arena, "player:downed")
	player.global_position = Vector2.ZERO
	player.hp_max = 100.0
	player.hp = 5.0
	var hostile: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(_arena, DOWNER_ID, Vector2(40.0, 0.0))
	)
	TestSupport.place_at_edge_gap(hostile, player, GAP_PX)
	hostile.blow_type = blow_type
	hostile.cooldowns.clear()
	hostile.mana_component.reset()

	hostile.verb_controller.resolve("strike", {"target": player})

	assert_bool(player.is_downed).is_true()
	assert_array(_deaths).is_empty()
	_arena.turn_controller.request_downed_action(player.actor_id, DownedResolver.LET_GO)
	assert_int(_deaths.size()).is_equal(1)
	return _deaths[0] if _deaths.size() == 1 else {}


func _record_death(payload: Dictionary) -> void:
	_deaths.append(payload)


## `test_blow_rider.gd::_replica_side`, copied: a subtree whose multiplayer API
## holds a client peer that never connects, so a body added under it is a replica
## (`ActorAttributes.is_replica`).
func _replica_side() -> Dictionary:
	var root := Node.new()
	root.name = "ReplicaRoot"
	get_tree().root.add_child(root)
	var api := SceneMultiplayer.new()
	var peer := ENetMultiplayerPeer.new()
	assert_int(peer.create_client("127.0.0.1", 9)).is_equal(OK)
	api.multiplayer_peer = peer
	get_tree().set_multiplayer(api, root.get_path())
	return {"root": root, "peer": peer, "api": api}


func _free_replica_side(side: Dictionary) -> void:
	var root: Node = side["root"]
	(side["api"] as SceneMultiplayer).multiplayer_peer = null
	(side["peer"] as ENetMultiplayerPeer).close()
	get_tree().set_multiplayer(null, root.get_path())
	root.free()
