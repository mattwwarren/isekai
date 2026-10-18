extends GdUnitTestSuite

## The world a `when` reads (RFC 0012 B10; D-OVERLAY, D-READ and D-TYPE are RFC
## 0012 proposals, not yet in ARCHITECTURE.md). `WorldReader.read` joins the
## floor overlay under a body to `MotifMatcher.evaluate_condition`'s `world`
## mapping: `terrain` is the live type under the body, `last_damage_type` the type
## of the body's own previous verb Event, and `opponents_in_reach` is never
## populated. An absent datum is an absent key, which the evaluator reads as a
## silent false.
##
## Every on-cell versus off-cell case uses a floor with no `ambient` and one
## written cell: an ambient is the baseline under every cell.

const CELL := Vector2i(6, 4)
const TERRAIN_HEAT := {"field": "terrain", "op": "eq", "value": "heat"}
const TYPED_ID := "skill:typed"
const GAP_PX := 20.0

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = TestSupport.add_player_to_arena(self, _arena, "player:reader")
	_player.hp_max = TestSupport.ROOMY_CEILING
	_player.hp = TestSupport.ROOMY_CEILING
	_player.global_position = TestSupport.cell_center(CELL)


func after_test() -> void:
	# A floor rebuild queues the floor it retires; let those frees land.
	await get_tree().process_frame
	await get_tree().process_frame
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


# --- terrain ---------------------------------------------------------------------


func test_terrain_reads_the_live_cell_under_the_body() -> void:
	_heat_at(CELL)
	var ctx := TestSupport.make_ctx()

	var on := WorldReader.read(_player)
	_player.global_position = TestSupport.cell_center(CELL + Vector2i.RIGHT)
	var off := WorldReader.read(_player)

	assert_dict(on).is_equal({"terrain": "heat"})
	assert_dict(off).is_empty()
	assert_bool(MotifMatcher.evaluate_condition(TERRAIN_HEAT, ctx, on)).is_true()
	assert_bool(MotifMatcher.evaluate_condition(TERRAIN_HEAT, ctx, off)).is_false()
	var not_equal := {"field": "terrain", "op": "ne", "value": "heat"}
	assert_bool(MotifMatcher.evaluate_condition(not_equal, ctx, off)).is_false()
	assert_bool(MotifMatcher.evaluate_condition({"not": TERRAIN_HEAT}, ctx, off)).is_true()


func test_an_expired_cell_is_absent() -> void:
	_arena.floor_overlay.write_cells([CELL], "heat", 40, 10)
	TestSupport.set_tick(_arena, 10)

	assert_dict(WorldReader.read(_player)).is_empty()


func test_a_freed_overlay_is_absent_and_never_errors() -> void:
	_heat_at(CELL)
	_arena.get_node("FloorOverlay").free()

	await assert_error(func() -> void: WorldReader.read(_player)).is_success()
	assert_dict(WorldReader.read(_player)).is_empty()


func test_a_body_outside_any_arena_reads_no_terrain() -> void:
	var loose: PlayerActor = auto_free(TestSupport.make_player("player:loose"))
	add_child(loose)

	assert_dict(WorldReader.read(loose)).is_empty()
	assert_dict(WorldReader.read(null)).is_empty()
	assert_dict(WorldReader.read(loose, "chill")).is_equal({"last_damage_type": "chill"})


## D-TYPE (an RFC 0012 proposal): `dark` and `light` have no engine effect yet,
## so terrain of either type reads as no terrain, as a strike of either is
## untyped. A type outside the contract's set is absent too.
func test_a_disabled_or_unknown_type_is_absent() -> void:
	for ambient: String in ["dark", "light"]:
		_arena.build_floor(TestSupport.overlay_floor_doc({"damage_type": ambient, "intensity": 30}))
		_player.global_position = TestSupport.cell_center(CELL)
		assert_dict(WorldReader.read(_player)).override_failure_message(ambient).is_empty()
	_arena.build_floor(TestSupport.overlay_floor_doc(null))
	_arena.floor_overlay.write_cells([CELL], "plasma", 30, FloorOverlay.NO_EXPIRY)
	_player.global_position = TestSupport.cell_center(CELL)

	assert_dict(WorldReader.read(_player)).is_empty()


# --- last_damage_type --------------------------------------------------------------


func test_a_typed_strike_sets_the_last_damage_type_and_the_next_read_carries_it() -> void:
	var enemy := _enemy_beside()

	var event := _typed_strike(enemy)

	assert_str(str(event.get("damage_type", ""))).is_equal("heat")
	assert_str(_player.verb_controller._last_damage_type).is_equal("heat")
	var world := WorldReader.read(_player, _player.verb_controller._last_damage_type)
	assert_str(str(world.get("last_damage_type", ""))).is_equal("heat")
	var gated := {"field": "last_damage_type", "op": "eq", "value": "heat"}
	assert_bool(MotifMatcher.evaluate_condition(gated, TestSupport.make_ctx(), world)).is_true()


func test_an_untyped_verb_clears_it_and_the_key_is_absent() -> void:
	var enemy := _enemy_beside()
	_typed_strike(enemy)

	_player.verb_controller.resolve("observe", {"target": enemy})

	assert_str(_player.verb_controller._last_damage_type).is_empty()
	assert_bool(WorldReader.read(_player, "").has("last_damage_type")).is_false()


## A hazard hit emits no Event, so it never sets the body's last damage type.
func test_a_hazard_hit_does_not_set_it() -> void:
	var enemy := _enemy_beside()
	_typed_strike(enemy)
	_arena.floor_overlay.write_cells([CELL], "chill", 40, FloorOverlay.NO_EXPIRY)
	var hp_before := _player.hp

	HazardTick.after_beat(_arena)

	assert_float(_player.hp).is_less(hp_before)
	assert_str(_player.verb_controller._last_damage_type).is_equal("heat")


## R6a: a respawn clears it beside the hp refill; a floor change does not (the last
## Event is still the last Event).
func test_a_respawn_clears_it_and_a_floor_change_does_not() -> void:
	_arena.build_floor(TestSupport.overlay_floor_doc(null))
	_player.global_position = TestSupport.cell_center(CELL)
	var enemy := _enemy_beside()
	_typed_strike(enemy)

	_arena.build_floor(TestSupport.overlay_floor_doc(null))
	assert_str(_player.verb_controller._last_damage_type).is_equal("heat")

	_arena.game_over._respawn_player_after_death(_player)
	assert_str(_player.verb_controller._last_damage_type).is_empty()


# --- opponents_in_reach and the key set ----------------------------------------------


## Deliberately unpopulated: "reach" is undefined for it, so the key is never in
## the mapping and a `when` on it is false by design.
func test_opponents_in_reach_is_never_populated() -> void:
	_heat_at(CELL)
	_enemy_beside()
	var world := WorldReader.read(_player, "heat")
	assert_bool(world.has("opponents_in_reach")).is_false()

	var gated := (
		TestSupport
		. make_effect_skill(
			[
				{
					"target": "verb.dodge.cooldown_turns",
					"op": "add",
					"value": 1,
					"when": {"field": "opponents_in_reach", "op": "ge", "value": 0},
					"duration": "instant",
				}
			]
		)
	)
	assert_bool(SkillLedger.apply_grant(_player.actor_id, gated)).is_true()
	TestSupport.prime_dodge_burst(_player)
	var interpreted := EffectInterpreter.effective_spec(
		_player,
		"dodge",
		_player.verb_controller.verb_params.get_spec("dodge"),
		TestSupport.make_ctx(),
		WorldReader.read(_player, "heat")
	)

	assert_array(interpreted["fired_skill_ids"]).contains_exactly(["skill:test"])
	assert_int((interpreted["spec"] as VerbSpec).cooldown_turns).is_equal(
		TestSupport.BASE_DODGE_COOLDOWN_TURNS
	)


func test_every_key_read_can_return_is_a_world_field() -> void:
	_heat_at(CELL)

	var world := WorldReader.read(_player, "chill")

	assert_array(world.keys()).contains_exactly_in_any_order(["terrain", "last_damage_type"])
	for key: Variant in world.keys():
		assert_bool(ContractConditionChecks.world_fields().has(key)).is_true()


func _heat_at(cell: Vector2i) -> void:
	(
		assert_int(_arena.floor_overlay.write_cells([cell], "heat", 40, FloorOverlay.NO_EXPIRY))
		. is_equal(1)
	)


func _enemy_beside() -> EnemySquare:
	var enemy := TestSupport.add_enemy_to_arena(_arena, "enemy:reader", Vector2.ZERO)
	enemy.process_mode = Node.PROCESS_MODE_DISABLED
	enemy.hp_max = TestSupport.ROOMY_CEILING
	enemy.hp = TestSupport.ROOMY_CEILING
	TestSupport.place_at_edge_gap(enemy, _player, GAP_PX)
	return enemy


## A heat-typed strike through the real `VerbController.resolve`: a skill whose
## `verb.strike.power` effect is a `mul` by 1.0 carrying `heat`, triggered by the
## shipped `dodge_burst`, primed first. Out of a fight, so no verb costs mana.
func _typed_strike(enemy: EnemySquare) -> Dictionary:
	var effect := {
		"target": "verb.strike.power",
		"op": "mul",
		"value": 1.0,
		"when": null,
		"duration": "instant",
		"damage_type": "heat",
	}
	if SkillLedger.skills_for(_player.actor_id).is_empty():
		var skill := TestSupport.make_effect_skill([effect], {"id": TYPED_ID})
		assert_bool(SkillLedger.apply_grant(_player.actor_id, skill)).is_true()
	TestSupport.prime_dodge_burst(_player)
	_player.cooldowns.clear()
	_player.mana_component.reset()
	return _player.verb_controller.resolve("strike", {"target": enemy})
