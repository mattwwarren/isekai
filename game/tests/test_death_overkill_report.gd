extends GdUnitTestSuite

# RFC 0013 B2 (#799, D-OVERKILL): the authority measures the killing blow at the
# death edge and `GameOverFlow._report_persona_death` reports it. Every player,
# every persona-backed body and every hostile now sends a `death` frame carrying
# `overkill` and `verb`, plus `damage_type` for a typed kill. A player's edge is
# the downing blow (D-DOWNED), reported at its later death. A remote client never
# computes the figure (D-AUTH). The hazard kill lives in `test_hazard_tick.gd`,
# beside the hazard fixtures it needs.

const FLOOR_INDEX := 2
const EPSILON := 0.000001
const KILLER := "player:1"
const DOWNER := "enemy:x"
## Off the player at the origin and inside the strike's reach.
const NEAR := Vector2(20.0, 0.0)

var _arena: Arena
var _deaths: Array = []
var _heat_type := ""


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_deaths = []
	_heat_type = ContractLoader.damage_types()[0]
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.floor_index = FLOOR_INDEX
	EventSink.death_submitted.connect(_record_death)


func after_test() -> void:
	EventSink.death_submitted.disconnect(_record_death)
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_an_exact_kill_reports_overkill_one() -> void:
	var enemy := _hostile("enemy:exact", 10.0)

	enemy.take_damage(10.0, KILLER, VerbParams.STRIKE)

	var frame := _only_frame()
	assert_float(float(frame.get("overkill", 0.0))).is_equal_approx(1.0, EPSILON)
	assert_str(str(frame.get("verb", ""))).is_equal(VerbParams.STRIKE)
	assert_bool(frame.has(ContractVocabulary.DAMAGE_TYPE_FIELD)).is_false()
	assert_str(str(frame.get("killer", ""))).is_equal(KILLER)


func test_a_large_overkill_reports_damage_over_hp_before() -> void:
	var small := _hostile("enemy:small", 10.0)
	small.take_damage(45.0, KILLER, VerbParams.STRIKE)
	# `hp_max` set too: the default 100 would make `hp_max * 2.0` a 5.0 overkill.
	var big := _hostile("enemy:big", 40.0)
	big.hp_max = 40.0

	big.take_damage(big.hp_max * 2.0, KILLER)

	assert_int(_deaths.size()).is_equal(2)
	if _deaths.size() != 2:
		return
	assert_float(float(_deaths[0]["overkill"])).is_equal_approx(4.5, EPSILON)
	assert_float(float(_deaths[1]["overkill"])).is_equal_approx(2.0, EPSILON)
	assert_str(str(_deaths[1]["verb"])).is_equal(VerbParams.STRIKE)
	for frame: Dictionary in _deaths:
		_assert_legal(frame)


func test_a_typed_kill_reports_its_damage_type() -> void:
	var enemy := _hostile("enemy:typed", 10.0)

	enemy.take_damage(30.0, KILLER, VerbParams.STRIKE, _heat_type)

	var frame := _only_frame()
	assert_float(float(frame.get("overkill", 0.0))).is_equal_approx(3.0, EPSILON)
	assert_str(str(frame.get(ContractVocabulary.DAMAGE_TYPE_FIELD, ""))).is_equal(_heat_type)


## The figure is the damage actually dealt, after resistance: 12 power at half
## heat resistance is a 6.0 blow into 4.0 HP.
func test_a_typed_strike_through_strikeswing_reports_the_resisted_damage() -> void:
	var player := TestSupport.add_player_to_arena(self, _arena, KILLER)
	player.global_position = Vector2.ZERO
	var enemy := _hostile("enemy:resists", 4.0)
	enemy.resist = {_heat_type: 0.5}
	var spec: VerbSpec = player.verb_controller.verb_params.get_spec(VerbParams.STRIKE)

	var outcome := StrikeSwing.resolve(player, spec, enemy, "", _heat_type)

	assert_str(outcome).is_equal("success")
	var frame := _only_frame()
	assert_float(float(frame.get("overkill", 0.0))).is_equal_approx(spec.power * 0.5 / 4.0, EPSILON)
	assert_str(str(frame.get("verb", ""))).is_equal(VerbParams.STRIKE)
	assert_str(str(frame.get(ContractVocabulary.DAMAGE_TYPE_FIELD, ""))).is_equal(_heat_type)
	assert_str(str(frame.get("killer", ""))).is_equal(KILLER)


func test_a_player_strike_through_the_verb_controller_reports_strike() -> void:
	var player := TestSupport.add_player_to_arena(self, _arena, KILLER)
	player.global_position = Vector2.ZERO
	var hp_before := 4.0
	var enemy := _hostile("enemy:struck", hp_before)
	var spec: VerbSpec = player.verb_controller.verb_params.get_spec(VerbParams.STRIKE)

	player.verb_controller.resolve(VerbParams.STRIKE, {"target": enemy})

	var frame := _only_frame()
	assert_float(float(frame.get("overkill", 0.0))).is_equal_approx(spec.power / hp_before, EPSILON)
	assert_str(str(frame.get("verb", ""))).is_equal(VerbParams.STRIKE)
	assert_bool(frame.has(ContractVocabulary.DAMAGE_TYPE_FIELD)).is_false()


func test_verb_is_carried_through_take_damage() -> void:
	var enemy := _hostile("enemy:parried", 10.0)

	enemy.take_damage(10.0, "x", VerbParams.PARRY)

	assert_str(str(_only_frame().get("verb", ""))).is_equal(VerbParams.PARRY)


## Before B2 an anonymous body was silent. A hostile one is now reported (the
## `RunState._record_hostile_defeat` clause), so the bravest's kill reaches the
## oracle like any other.
func test_an_anonymous_hostile_death_now_sends_a_frame() -> void:
	var enemy: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(_arena, "enemy:room:1:0:0", NEAR)
	)
	assert_str(enemy.persona_id).is_empty()
	assert_str(enemy.disposition_kind()).is_equal(Actor.DISPOSITION_HOSTILE)

	enemy.take_damage(enemy.hp_max * 10.0, KILLER)

	assert_int(_deaths.size()).is_equal(1)
	_only_frame()


func test_an_anonymous_neutral_npc_still_reports_nothing() -> void:
	var npc: NPCSquare = auto_free(
		TestSupport.add_npc_to_arena(_arena, "npc:room:0:1", Vector2.ZERO)
	)
	assert_str(npc.disposition_kind()).is_not_equal(Actor.DISPOSITION_HOSTILE)

	npc.take_damage(npc.hp_max * 2.0, KILLER)

	assert_array(_deaths).is_empty()


func test_a_persona_backed_npc_death_carries_the_pair() -> void:
	var npc: NPCSquare = auto_free(
		TestSupport.add_npc_to_arena(
			_arena,
			"npc:persona:2:0",
			Vector2.ZERO,
			TestSupport.make_persona("persona:2:0", "Oreni")
		)
	)

	npc.take_damage(npc.hp_max * 2.0, KILLER)

	var frame := _only_frame()
	assert_str(str(frame.get("actor", ""))).is_equal("npc:persona:2:0")
	assert_float(float(frame.get("overkill", 0.0))).is_equal_approx(2.0, EPSILON)
	assert_str(str(frame.get("verb", ""))).is_equal(VerbParams.STRIKE)


## `EventSink.submit_death` refuses an empty killer, so a lethal blow with no
## attribution names the body itself, the convention a player's bleed-out
## already reports under.
func test_a_hostile_with_no_killer_id_names_itself() -> void:
	var enemy := _hostile("enemy:unattributed", 10.0)

	enemy.take_damage(25.0)

	var frame := _only_frame()
	assert_str(str(frame.get("killer", ""))).is_equal(enemy.actor_id)


## D-DOWNED: the measurement is the downing blow, 250 into 100, and the death
## that follows from the downed state reports it. A hit on the downed body is
## not a second edge and leaves the stamp alone.
func test_a_players_death_frame_carries_the_downing_blow() -> void:
	var player := TestSupport.add_player_to_arena(self, _arena, "player:down")
	TestSupport.down_player(self, player, 100.0, DOWNER, 250.0)
	assert_array(_deaths).is_empty()
	var blow: KillingBlow = player.killing_blow
	assert_object(blow).is_not_null()

	player.take_damage(500.0, "enemy:y")

	assert_bool(is_same(player.killing_blow, blow)).is_true()
	_arena.turn_controller.request_downed_action(player.actor_id, DownedResolver.LET_GO)
	var frame := _only_frame()
	assert_float(float(frame.get("overkill", 0.0))).is_equal_approx(2.5, EPSILON)
	assert_str(str(frame.get("verb", ""))).is_equal(VerbParams.STRIKE)
	assert_str(str(frame.get("killer", ""))).is_equal(DOWNER)
	assert_bool(frame.has(ContractVocabulary.DAMAGE_TYPE_FIELD)).is_false()


func test_a_players_typed_downing_blow_rides_its_death_frame() -> void:
	var player := TestSupport.add_player_to_arena(self, _arena, "player:chilled")
	player.hp_max = 100.0
	player.hp = 100.0

	player.take_damage(250.0, DOWNER, VerbParams.STRIKE, "chill")
	assert_bool(player.is_downed).is_true()
	_arena.turn_controller.request_downed_action(player.actor_id, DownedResolver.LET_GO)

	var frame := _only_frame()
	assert_float(float(frame.get("overkill", 0.0))).is_equal_approx(2.5, EPSILON)
	assert_str(str(frame.get(ContractVocabulary.DAMAGE_TYPE_FIELD, ""))).is_equal("chill")


## Only a direct call reaches a death with no downing edge before it; the frame
## then reports the unmeasured default rather than being refused.
func test_a_player_death_with_no_blow_on_record_reports_the_default() -> void:
	var player := TestSupport.add_player_to_arena(self, _arena, "player:unmeasured")
	assert_object(player.killing_blow).is_null()

	_arena.game_over.handle_death(player)

	var frame := _only_frame()
	assert_float(float(frame.get("overkill", 0.0))).is_equal(1.0)
	assert_str(str(frame.get("verb", ""))).is_equal(VerbParams.STRIKE)
	assert_bool(frame.has(ContractVocabulary.DAMAGE_TYPE_FIELD)).is_false()
	assert_str(str(frame.get("killer", ""))).is_equal(player.actor_id)


## Once per death: the `was_alive` edge measures, and a corpse hit again is
## neither re-measured nor re-reported. The bare body (no arena) proves the
## measurement itself, independent of the report.
func test_a_hit_on_a_corpse_adds_nothing() -> void:
	var enemy := _hostile("enemy:corpse", 10.0)
	enemy.take_damage(25.0, KILLER)
	enemy.take_damage(25.0, KILLER)
	enemy.take_damage(25.0, KILLER)
	assert_int(_deaths.size()).is_equal(1)

	var bare: EnemySquare = auto_free(TestSupport.make_enemy("enemy:bare"))
	# In the tree (so its components are ready) but in no arena.
	add_child(bare)
	bare.hp = 10.0
	bare.take_damage(25.0, KILLER)
	var blow: KillingBlow = bare.killing_blow
	assert_object(blow).is_not_null()
	bare.take_damage(1000.0, KILLER)

	assert_bool(is_same(bare.killing_blow, blow)).is_true()
	assert_float(bare.killing_blow.overkill).is_equal_approx(2.5, EPSILON)


## D-AUTH: a client applying a replicated lethal hp drop computes no figure.
func test_a_non_authority_arena_computes_nothing() -> void:
	var enemy := _hostile("enemy:remote", 10.0)
	_arena.set_multiplayer_authority(2)

	enemy.take_damage(1000.0, KILLER)

	assert_float(enemy.hp).is_equal(0.0)
	assert_object(enemy.killing_blow).is_null()
	assert_array(_deaths).is_empty()
	_arena.set_multiplayer_authority(1)


## Co-op rebirth (another body still stands) drops the stamp with the rest of
## the life it described.
func test_rebirth_clears_the_players_stale_blow() -> void:
	_arena.run_state.start_run(20260924)
	var first := TestSupport.add_player_to_arena(self, _arena, "player:first")
	var second := TestSupport.add_player_to_arena(self, _arena, "player:second")
	second.owner_peer_id = 2
	TestSupport.down_player(self, first, 100.0, DOWNER, 250.0)
	_arena.turn_controller.request_downed_action(first.actor_id, DownedResolver.LET_GO)
	assert_object(first.killing_blow).is_not_null()

	await TestSupport.finish_death(self, _arena)

	assert_bool(_arena.run_state.is_active()).is_true()
	assert_bool(first.is_dead).is_false()
	assert_object(first.killing_blow).is_null()


## A hostile at `NEAR` standing on `hp`, freed with the suite.
func _hostile(actor_id: String, hp: float) -> EnemySquare:
	var enemy: EnemySquare = auto_free(TestSupport.add_enemy_to_arena(_arena, actor_id, NEAR))
	enemy.hp = hp
	return enemy


## The one frame the case expects, held to the contract on its own and wrapped
## as the link would send it. `{}` when there was not exactly one.
func _only_frame() -> Dictionary:
	assert_int(_deaths.size()).is_equal(1)
	if _deaths.size() != 1:
		return {}
	var frame: Dictionary = _deaths[0]
	_assert_legal(frame)
	return frame


func _assert_legal(frame: Dictionary) -> void:
	assert_array(ContractLoader.validate("death", frame)).is_empty()
	var message := {"type": "death", "seq": 1, "payload": frame}
	assert_array(ContractLoader.validate("link_message", message)).is_empty()


## A seventh private copy of the recorder six sibling suites keep: the autoload
## connect/disconnect pair has to name a method this suite owns.
func _record_death(payload: Dictionary) -> void:
	_deaths.append(payload)
