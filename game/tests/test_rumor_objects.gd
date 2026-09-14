extends GdUnitTestSuite

# R4: a rumor is a persisted object, not a line of dialogue. A persona holds ids
# drawn from its floor's own pool; the body resolves them into the objects
# themselves, and a social verb moves an object rather than a string.

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_enemy = auto_free(TestSupport.make_enemy())
	_arena.actors.add_child(_enemy, true)
	_player.global_position = Vector2.ZERO
	_enemy.global_position = Vector2(60.0, 0.0)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_apply_persona_resolves_held_ids_into_rumor_objects() -> void:
	var npc: NPCSquare = auto_free(TestSupport.make_npc("npc:persona:0:0"))
	_arena.actors.add_child(npc, true)

	npc.apply_persona(_persona(["rumor:0:0"]), _pool())

	assert_int(npc.rumors.size()).is_equal(1)
	assert_str(str(npc.rumors[0]["id"])).is_equal("rumor:0:0")
	assert_str(str(npc.rumors[0]["text"])).is_equal("The warden keeps the third key")


func test_an_id_with_no_match_in_the_pool_is_skipped_rather_than_erroring() -> void:
	"""An empty rumor list is legal, so a dangling id must under-fill, not crash."""
	var npc: NPCSquare = auto_free(TestSupport.make_npc("npc:persona:0:0"))
	_arena.actors.add_child(npc, true)

	npc.apply_persona(_persona(["rumor:0:0", "rumor:nowhere"]), _pool())

	assert_int(npc.rumors.size()).is_equal(1)


func test_a_persona_applied_with_no_pool_holds_no_rumors() -> void:
	var npc: NPCSquare = auto_free(TestSupport.make_npc("npc:persona:0:0"))
	_arena.actors.add_child(npc, true)

	npc.apply_persona(_persona(["rumor:0:0"]))

	assert_array(npc.rumors).is_empty()


func test_apply_persona_records_the_persona_id_on_the_body() -> void:
	var npc: NPCSquare = auto_free(TestSupport.make_npc("npc:persona:0:0"))
	_arena.actors.add_child(npc, true)

	npc.apply_persona(_persona([]), _pool())

	assert_str(npc.persona_id).is_equal("persona:0:0")


func test_take_rumor_hands_back_the_object_and_spends_it() -> void:
	_enemy.rumors.assign([_rumor()])

	var taken: Dictionary = _enemy.take_rumor()

	assert_str(str(taken["id"])).is_equal("rumor:0:0")
	assert_bool(_enemy.has_rumor()).is_false()


func test_take_rumor_on_an_empty_pocket_returns_an_empty_object() -> void:
	_enemy.rumors.clear()

	assert_bool(_enemy.take_rumor().is_empty()).is_true()
	assert_bool(_enemy.has_rumor()).is_false()


## Both extraction verbs now move the same thing: intimidate's existing branch
## and persuade's new one hand over an object, not a string.
func test_a_successful_persuade_moves_a_rumor_object_to_the_persuader() -> void:
	_prime_break()
	_enemy.rumors.assign([_rumor()])

	_player.verb_controller.resolve("persuade", {"target": _enemy})

	assert_str(_enemy.will_break_state).is_equal(SocialParams.YIELD_STATE)
	assert_bool(_enemy.has_rumor()).is_false()
	assert_int(_player.rumors.size()).is_equal(1)
	assert_str(str(_player.rumors[0]["text"])).is_equal("The warden keeps the third key")


func test_a_successful_intimidate_moves_a_rumor_object_too() -> void:
	_prime_break()
	_enemy.hp = _enemy.hp_max
	_enemy.rumors.assign([_rumor()])

	_player.verb_controller.resolve("intimidate", {"target": _enemy})

	assert_str(_enemy.will_break_state).is_equal(SocialParams.EXTRACT_STATE)
	assert_int(_player.rumors.size()).is_equal(1)
	assert_str(str(_player.rumors[0]["id"])).is_equal("rumor:0:0")


func test_a_yield_from_a_square_holding_nothing_extracts_nothing() -> void:
	_prime_break()
	_enemy.rumors.clear()

	_player.verb_controller.resolve("persuade", {"target": _enemy})

	assert_str(_enemy.will_break_state).is_equal(SocialParams.YIELD_STATE)
	assert_array(_player.rumors).is_empty()


## The rumor pool is the floor's, so a rumor a body carries is still a legal
## contract document on its own (R4's promotion).
func test_a_carried_rumor_is_a_legal_contract_document() -> void:
	_prime_break()
	_enemy.rumors.assign([_rumor()])

	_player.verb_controller.resolve("persuade", {"target": _enemy})

	assert_array(ContractLoader.validate("rumor", _player.rumors[0])).is_empty()


func _rumor() -> Dictionary:
	return {
		"id": "rumor:0:0",
		"about": "floor",
		"subject": "0",
		"text": "The warden keeps the third key",
	}


func _pool() -> Dictionary:
	return {"rumor:0:0": _rumor()}


func _persona(held: Array) -> Dictionary:
	return {
		"id": "persona:0:0",
		"name": "Oreni",
		"room": "room:0",
		"archetype": "lamplighter",
		"text": "Oreni keeps the lamps.",
		"rumors": held,
		"disposition": 0.0,
		"will_max": 40,
		"hp_max": 40,
	}


func _prime_break() -> void:
	_player.stamina_component.reset()
	_player.cooldowns.clear()
	_enemy.disposition = -0.5
	_enemy.will = 1.0
	_enemy.will_break_state = ""
	_enemy.will_break_until_ms = 0
	_enemy.dialogue_affordance_open = false
