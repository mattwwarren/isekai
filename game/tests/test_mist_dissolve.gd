extends GdUnitTestSuite

# RFC 0013 B3 (#801, D-OVERKILL): an overkilled body dissolves to mist. The
# authority decides once, at the death edge (`GameOverFlow.handle_death`), and
# replicates one bool, `Actor.dissolves_to_mist`; the overkill number never
# leaves it (D-AUTH). A body mists only when the killing blow was its first hit
# (pre-blow HP equal to `hp_max`) at an overkill at or above
# `KillingBlow.MIST_OVERKILL_THRESHOLD`, and only an ordinary hostile
# `EnemySquare`: never a boss, a persona-backed body, a hazard kill, a neutral
# body or a player. Floor five's bravest is an ordinary hostile and mists.
#
# The mist is presentation only: the death frame, the XP, the dead-spawn record,
# the clock and the turn queue are the same for a mist and a plain death; only
# the fade's span differs. The remote-client half lives in
# `test_networking_mist.gd`.

const FLOOR_INDEX := 2
const BODY_HP := 10.0
const KILLER := "player:1"
## Off the player at the origin and inside the strike's reach.
const NEAR := Vector2(20.0, 0.0)
const RUN_SEED := 20261024
## One frame of the manual fade clock, in seconds: 100 ms a step, exact in
## floating point, so 400 and 600 ms land on a step.
const FADE_STEP_S := 0.1
const ABOVE_THE_THRESHOLD := 4.0
const BELOW_THE_THRESHOLD := 2.0

var _arena: Arena
var _deaths: Array = []
var _heat_type := ""


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	DamageNumbers.clear()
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
	DamageNumbers.clear()
	HitStop.reset()
	TestSupport.assert_input_flag_clear(self)


# --- Eligible: mists -----------------------------------------------------------


func test_an_ordinary_hostile_one_shot_from_full_hp_dissolves() -> void:
	var enemy := _hostile("enemy:room:1:0:0")

	enemy.take_damage(_at_threshold(), KILLER, VerbParams.STRIKE)

	assert_float(enemy.hp).is_equal(0.0)
	assert_bool(enemy.dissolves_to_mist).is_true()
	_only_frame()


## Not a distinct class: the bravest is an `EnemySquare` with an empty
## `persona_id`, so it mists exactly like a hollow, with no clause naming it.
func test_floor_fives_bravest_dissolves() -> void:
	_arena.floor_index = 5
	var bravest := _hostile(FloorSpawner.miniboss_actor_id("event:5:0"))
	bravest.archetype = ContractVocabulary.BRAVEST_ARCHETYPE
	bravest.persona_name = "The Bravest"
	assert_str(bravest.persona_id).is_empty()

	bravest.take_damage(_at_threshold(), KILLER)

	assert_bool(bravest.dissolves_to_mist).is_true()
	_only_frame()


func test_overkill_exactly_at_the_threshold_dissolves() -> void:
	var enemy := _hostile("enemy:at")

	enemy.take_damage(BODY_HP * KillingBlow.MIST_OVERKILL_THRESHOLD, KILLER)

	assert_float(enemy.killing_blow.overkill).is_equal(KillingBlow.MIST_OVERKILL_THRESHOLD)
	assert_bool(enemy.dissolves_to_mist).is_true()


func test_overkill_just_below_the_threshold_does_not() -> void:
	var enemy := _hostile("enemy:below")

	enemy.take_damage(BODY_HP * KillingBlow.MIST_OVERKILL_THRESHOLD - 0.1, KILLER)

	assert_float(enemy.hp).is_equal(0.0)
	assert_bool(enemy.dissolves_to_mist).is_false()
	_only_frame()


# --- Never mists -----------------------------------------------------------------


## However large the overkill, a finishing blow on a body that was already hit is
## not a first hit. Both ways a body can be short of its maximum: struck before,
## or spawned short.
func test_a_finishing_blow_on_a_damaged_body_never_dissolves_even_at_huge_overkill() -> void:
	var struck := _hostile("enemy:struck")
	struck.take_damage(1.0, KILLER)
	assert_float(struck.hp).is_greater(0.0)
	struck.take_damage(1.0e6, KILLER)
	var short := _hostile("enemy:short")
	short.hp = BODY_HP * 0.5

	short.take_damage(1.0e6, KILLER)

	assert_bool(struck.dissolves_to_mist).is_false()
	assert_bool(short.dissolves_to_mist).is_false()
	assert_int(_deaths.size()).is_equal(2)


func test_a_boss_never_dissolves() -> void:
	var boss := _hostile(FloorSpawner.BOSS_ACTOR_ID)

	boss.take_damage(BODY_HP * 10.0, KILLER)

	assert_float(boss.hp).is_equal(0.0)
	assert_bool(boss.dissolves_to_mist).is_false()
	_only_frame()


## Both bodies a persona can ride: the NPC production builds, and an
## `EnemySquare` carrying the field the rule names (as `test_hazard_tick.gd`
## does), each hostile, at full HP, at overkill 10.
func test_a_persona_backed_hostile_never_dissolves() -> void:
	var npc: NPCSquare = auto_free(
		TestSupport.add_npc_to_arena(
			_arena, "npc:persona:2:0", NEAR, TestSupport.make_persona("persona:2:0", "Oreni")
		)
	)
	npc.disposition = -1.0
	npc.hp_max = BODY_HP
	npc.hp = BODY_HP
	var enemy := _hostile("enemy:persona")
	enemy.persona_id = "persona:2:1"

	npc.take_damage(BODY_HP * 10.0, KILLER)
	enemy.take_damage(BODY_HP * 10.0, KILLER)

	assert_bool(npc.dissolves_to_mist).is_false()
	assert_bool(enemy.dissolves_to_mist).is_false()
	assert_int(_deaths.size()).is_equal(2)


## The mist shows the player's power, not the floor's.
func test_a_hazard_kill_never_dissolves() -> void:
	var enemy := _hostile("enemy:scorched")

	enemy.take_damage(BODY_HP * 10.0, HazardTick.source_id(_heat_type), "", _heat_type)

	assert_float(enemy.hp).is_equal(0.0)
	assert_bool(enemy.dissolves_to_mist).is_false()
	_only_frame()


func test_a_neutral_body_never_dissolves() -> void:
	var enemy := _hostile("enemy:neutral")
	enemy.disposition = 0.0

	enemy.take_damage(BODY_HP * 10.0, KILLER)

	assert_float(enemy.hp).is_equal(0.0)
	assert_bool(enemy.dissolves_to_mist).is_false()
	assert_array(_deaths).is_empty()


## Pins the `EnemySquare`-only clause, which is what lets `npc_square.tscn` leave
## the verdict out of its replication config: no production path makes an
## anonymous NPC hostile, and one forced hostile here still never mists.
func test_an_anonymous_npc_forced_hostile_never_dissolves() -> void:
	var npc: NPCSquare = auto_free(TestSupport.add_npc_to_arena(_arena, "npc:room:0:1", NEAR))
	npc.disposition = -1.0
	npc.hp_max = BODY_HP
	npc.hp = BODY_HP
	assert_str(npc.persona_id).is_empty()

	npc.take_damage(BODY_HP * 10.0, KILLER)

	assert_float(npc.hp).is_equal(0.0)
	assert_bool(npc.dissolves_to_mist).is_false()
	_only_frame()


func test_a_player_downing_and_death_never_set_the_verdict() -> void:
	var player := TestSupport.add_player_to_arena(self, _arena, "player:mistless")

	TestSupport.down_player(self, player, 100.0)

	assert_bool(player.dissolves_to_mist).is_false()
	_arena.turn_controller.request_downed_action(player.actor_id, DownedResolver.LET_GO)
	assert_bool(player.is_dead).is_true()
	assert_bool(player.dissolves_to_mist).is_false()


func test_a_death_with_no_blow_on_record_never_dissolves() -> void:
	var enemy := _hostile("enemy:unmeasured")
	enemy.hp = 0.0
	assert_object(enemy.killing_blow).is_null()

	_arena.game_over.handle_death(enemy)

	assert_bool(enemy.dissolves_to_mist).is_false()
	_only_frame()


# --- Presentation only -----------------------------------------------------------


## Acceptance: the mist does not change the death, the record, the clock or the
## turn queue. Two identical eligible bodies, one killed above the threshold and
## one below, read the same everywhere but the fade's span.
func test_a_mist_death_and_a_plain_death_differ_only_in_the_fade_span() -> void:
	_arena.run_state.start_run(RUN_SEED)
	var mist := _hostile("enemy:mist")
	var plain := _hostile("enemy:plain")
	var tick_before := _arena.now_tick()
	var queue_before := _arena.turn_controller._turn_queue.duplicate()
	# Floor 2 is a fodder floor: 70 split over its three bodies (#1217).
	var xp_per_kill := 23

	var xp_before := _arena.run_state.total_experience
	mist.take_damage(BODY_HP * ABOVE_THE_THRESHOLD, KILLER)
	var mist_xp := _arena.run_state.total_experience - xp_before
	xp_before = _arena.run_state.total_experience
	plain.take_damage(BODY_HP * BELOW_THE_THRESHOLD, KILLER)
	var plain_xp := _arena.run_state.total_experience - xp_before

	assert_bool(mist.dissolves_to_mist).is_true()
	assert_bool(plain.dissolves_to_mist).is_false()
	assert_int(_deaths.size()).is_equal(2)
	if _deaths.size() != 2:
		return
	var mist_frame: Dictionary = _deaths[0]
	var plain_frame: Dictionary = _deaths[1]
	var expected_keys := ["actor", "floor", "killer", "t_ms"]
	expected_keys.append_array(KillingBlow.unmeasured().report_fields().keys())
	expected_keys.sort()
	for frame: Dictionary in [mist_frame, plain_frame]:
		var keys := frame.keys()
		keys.sort()
		assert_array(keys).is_equal(expected_keys)
		_assert_legal(frame)
	assert_int(mist_xp).is_equal(xp_per_kill)
	assert_int(plain_xp).is_equal(xp_per_kill)
	for body: EnemySquare in [mist, plain]:
		assert_bool(_arena.floor_state.is_spawn_dead(FLOOR_INDEX, body.actor_id)).is_true()
		assert_float(body.hp).is_equal(0.0)
		assert_bool(body.is_targetable()).is_false()
		assert_bool(_arena.game_over._dying_non_players.has(body)).is_true()
		# A killed non-player stops blocking bodies at the killing blow, mist or
		# plain; only the fade's span differs (#459, D-WALL).
		assert_int(body.collision_layer).is_equal(0)
	assert_int(_arena.now_tick()).is_equal(tick_before)
	assert_array(_arena.turn_controller._turn_queue).is_equal(queue_before)

	var freed_at := _fade_until_freed([mist, plain])

	assert_float(float(freed_at.get(plain, -1.0))).is_equal(float(GameOverFlow.NPC_DEATH_FADE_MS))
	assert_float(float(freed_at.get(mist, -1.0))).is_equal(float(GameOverFlow.MIST_DISSOLVE_MS))
	assert_float(float(freed_at.get(mist, -1.0)) - float(freed_at.get(plain, -1.0))).is_equal(
		float(GameOverFlow.MIST_DISSOLVE_MS - GameOverFlow.NPC_DEATH_FADE_MS)
	)
	assert_int(_arena.now_tick()).is_equal(tick_before)
	assert_array(_arena.turn_controller._turn_queue).is_equal(queue_before)
	assert_int(_deaths.size()).is_equal(2)


func test_the_dissolve_leaves_the_fade_and_sweep_of_a_below_threshold_body_alone() -> void:
	var plain := _hostile("enemy:plain")

	plain.take_damage(BODY_HP * BELOW_THE_THRESHOLD, KILLER)

	assert_float(plain.death_fade_ms()).is_equal(float(GameOverFlow.NPC_DEATH_FADE_MS))
	assert_int(GameOverFlow.NPC_DEATH_FADE_MS).is_equal(400)
	var freed_at := _fade_until_freed([plain])
	assert_float(float(freed_at.get(plain, -1.0))).is_equal(400.0)


# --- Visual / D-CARD ---------------------------------------------------------------


func test_a_flagged_body_spawns_one_mist_node_on_the_feedback_edge() -> void:
	HitStop.headless_override = HitStop.HeadlessOverride.FORCE_CLIENT
	var enemy := _hostile("enemy:visual")
	var feedback := enemy.hit_feedback_component
	assert_object(feedback.active_mist()).is_null()

	enemy.hp = 0.0
	enemy.dissolves_to_mist = true
	for _frame in 4:
		feedback._process(0.0)

	assert_object(feedback.active_mist()).is_instanceof(MistDissolve)
	assert_int(_mist_children(enemy).size()).is_equal(1)
	assert_bool(is_same(feedback.active_mist().owner_actor, enemy)).is_true()


func test_the_headless_server_spawns_no_mist_node() -> void:
	HitStop.headless_override = HitStop.HeadlessOverride.FORCE_SERVER
	var enemy := _hostile("enemy:server")

	enemy.hp = 0.0
	enemy.dissolves_to_mist = true
	enemy.hit_feedback_component._process(0.0)

	assert_object(enemy.hit_feedback_component.active_mist()).is_null()
	assert_array(_mist_children(enemy)).is_empty()


## A late joiner receives an already-dead body with the flag set; the dissolve
## it missed is not replayed.
func test_a_body_that_spawned_already_flagged_does_not_replay_the_mist() -> void:
	HitStop.headless_override = HitStop.HeadlessOverride.FORCE_CLIENT
	var enemy: EnemySquare = auto_free(TestSupport.make_enemy("enemy:late"))
	enemy.hp = 0.0
	enemy.dissolves_to_mist = true
	_arena.actors.add_child(enemy, true)
	enemy.global_position = NEAR

	enemy.hit_feedback_component._process(0.0)

	assert_object(enemy.hit_feedback_component.active_mist()).is_null()
	assert_array(_mist_children(enemy)).is_empty()


## Progress is the body's own frame-delta fade accumulator, so a `--fixed-fps`
## capture and real time agree (D-WALL); the wall clock moving changes nothing.
func test_mist_progress_follows_the_fade_accumulator() -> void:
	HitStop.headless_override = HitStop.HeadlessOverride.FORCE_CLIENT
	var enemy := _hostile("enemy:progress")
	enemy.take_damage(BODY_HP * ABOVE_THE_THRESHOLD, KILLER)
	enemy.hit_feedback_component._process(0.0)
	var mist := enemy.hit_feedback_component.active_mist()
	assert_object(mist).is_not_null()
	if mist == null:
		return
	assert_float(enemy.death_fade_ms()).is_equal(float(GameOverFlow.MIST_DISSOLVE_MS))
	assert_float(mist.progress()).is_equal(0.0)

	var before_wall := mist.progress()
	OS.delay_msec(5)
	assert_float(mist.progress()).is_equal(before_wall)
	var last := 0.0
	while enemy.death_fade_elapsed_ms < enemy.death_fade_ms():
		enemy._advance_death_fade(FADE_STEP_S)
		assert_float(mist.progress()).is_greater(last)
		last = mist.progress()

	assert_float(mist.progress()).is_equal(1.0)


## D-CARD: a drawn effect, never a card or a line of text.
func test_the_mist_is_not_a_card() -> void:
	HitStop.headless_override = HitStop.HeadlessOverride.FORCE_CLIENT
	var enemy := _hostile("enemy:card")
	enemy.hp = 0.0
	enemy.hit_feedback_component._process(0.0)
	var numbers_before := DamageNumbers.live_count()

	enemy.dissolves_to_mist = true
	enemy.hit_feedback_component._process(0.0)

	var mist := enemy.hit_feedback_component.active_mist()
	assert_object(mist).is_not_null()
	if mist == null:
		return
	assert_array(mist.find_children("*", "Control", true, false)).is_empty()
	assert_array(mist.find_children("*", "Label", true, false)).is_empty()
	assert_int(DamageNumbers.live_count()).is_equal(numbers_before)


# --- Helpers ---------------------------------------------------------------------


## A hostile at `NEAR` standing at full HP: `hp` and `hp_max` both `BODY_HP`, so
## a first blow reads as one from full HP (B2's `_hostile` leaves `hp_max` at
## 100, which the mist rule would read as damaged). Freed with the suite.
func _hostile(actor_id: String) -> EnemySquare:
	var enemy: EnemySquare = auto_free(TestSupport.add_enemy_to_arena(_arena, actor_id, NEAR))
	enemy.hp_max = BODY_HP
	enemy.hp = BODY_HP
	return enemy


func _at_threshold() -> float:
	return BODY_HP * KillingBlow.MIST_OVERKILL_THRESHOLD


func _mist_children(actor: Actor) -> Array[Node]:
	return actor.find_children("*", "MistDissolve", true, false)


## Steps each corpse's fade clock by `FADE_STEP_S` and sweeps after each step,
## the way `Arena` does each frame, until all are freed. Returns each body's
## elapsed fade, in ms, on the step that freed it.
func _fade_until_freed(bodies: Array) -> Dictionary:
	var freed_at := {}
	for _step in 20:
		for body: Actor in bodies:
			if not freed_at.has(body):
				body._advance_death_fade(FADE_STEP_S)
		_arena.game_over._sweep_finished_fades()
		for body: Actor in bodies:
			if not freed_at.has(body) and body.is_queued_for_deletion():
				freed_at[body] = body.death_fade_elapsed_ms
		if freed_at.size() == bodies.size():
			break
	assert_int(freed_at.size()).is_equal(bodies.size())
	return freed_at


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


## An eighth private copy of the recorder sibling suites keep: the autoload
## connect/disconnect pair has to name a method this suite owns.
func _record_death(payload: Dictionary) -> void:
	_deaths.append(payload)
