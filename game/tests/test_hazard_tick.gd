extends GdUnitTestSuite


class FrameRecorder:
	extends RefCounted
	var frames: Array = []

	func _record(payload: Dictionary) -> void:
		frames.append(payload)


## Typed hazards (RFC 0012 B10; D-OVERLAY, D-TYPE and D-GAP are in
## ARCHITECTURE.md): once per beat (D-CLOCK), every
## targetable body standing on a hazardous overlay cell takes damage of that
## cell's type, on the authority only (D-AUTH). The cases drive
## `HazardTick.after_beat` directly or through the real turn-consuming decision
## that calls it, `Arena.on_turn_consumed`.
##
## Every on-cell versus off-cell case uses a floor with no `ambient` and one
## written cell: an ambient is the baseline under every cell without a live
## stored entry, so no cell on an ambient floor is hazard-free.

const CELL := Vector2i(6, 4)
## Well clear of `CELL`, for the bodies a case keeps off the hazard.
const AWAY := Vector2i(-6, -4)
const INTENSITY := 40
## The hottest cell the contract allows, so a 1 HP body is always on a lethal cell.
const SCORCHING := 100
const PERSONA_ID := "persona:2:0"
const ROAMING_ID := "enemy:room:1:0:0"
## A body this low dies or is downed by one tick at `SCORCHING`.
const LAST_LEGS := 1.0
const EPSILON := 0.000001
## The attribute each rider type lowers (RFC 0014's table, `contract/schema/common.json`).
const RIDER_ATTR := {"heat": "con", "chill": "dex"}

var _arena: Arena
var _player: PlayerActor
var _death_recorder: FrameRecorder
var _downed_recorder: FrameRecorder
var _heat_type := ""
var _heat: Dictionary


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_death_recorder = FrameRecorder.new()
	_downed_recorder = FrameRecorder.new()
	_heat_type = ContractLoader.damage_types()[0]
	_heat = {ContractVocabulary.DAMAGE_TYPE_FIELD: _heat_type, "intensity": 40}
	EventSink.death_submitted.connect(_death_recorder._record)
	EventSink.downed_submitted.connect(_downed_recorder._record)
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = TestSupport.add_player_to_arena(self, _arena, "player:hazard")
	_player.global_position = TestSupport.cell_center(AWAY)


func after_test() -> void:
	EventSink.death_submitted.disconnect(_death_recorder._record)
	EventSink.downed_submitted.disconnect(_downed_recorder._record)
	# A floor rebuild queues the floor it retires; let those frees land.
	await get_tree().process_frame
	await get_tree().process_frame
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


# --- Magnitude (R1) ----------------------------------------------------------


func test_a_body_on_a_heat_cell_loses_the_gap_scaled_base_exactly() -> void:
	var enemy := _hostile_at("enemy:heat", CELL)
	_heat_at(CELL, INTENSITY)

	HazardTick.after_beat(_arena)

	assert_float(enemy.hp_max - enemy.hp).is_equal_approx(_expected(INTENSITY, {}), EPSILON)
	assert_float(HazardTick.damage_for(INTENSITY, {}, _heat_type)).is_equal_approx(
		_expected(INTENSITY, {}), EPSILON
	)


func test_a_hotter_cell_deals_more() -> void:
	var mild := _hostile_at("enemy:mild", CELL)
	var hot := _hostile_at("enemy:hot", CELL + Vector2i.DOWN)
	_heat_at(CELL, 20)
	_heat_at(CELL + Vector2i.DOWN, 90)

	HazardTick.after_beat(_arena)

	assert_float(hot.hp_max - hot.hp).is_greater(mild.hp_max - mild.hp)
	assert_float(mild.hp_max - mild.hp).is_greater(0.0)


## R1: the floor's `resilience` bounds a shape when it is written (B9), so it is
## never read again here. A floor stating 90, one stating 10 and one stating none
## deal the same damage on the same cell.
func test_the_floors_resilience_is_not_an_input() -> void:
	var dealt: Array = []
	for resilience: Variant in [90, 10, null]:
		var doc := TestSupport.overlay_floor_doc(null)
		doc.erase(ContractFloorChecks.RESILIENCE_FIELD)
		if resilience != null:
			doc[ContractFloorChecks.RESILIENCE_FIELD] = resilience
		_arena.build_floor(doc)
		var enemy := _hostile_at("enemy:resilience:%s" % str(resilience), CELL)
		_heat_at(CELL, INTENSITY)
		HazardTick.after_beat(_arena)
		dealt.append(enemy.hp_max - enemy.hp)
		enemy.global_position = TestSupport.cell_center(AWAY + Vector2i.LEFT)

	for damage: float in dealt:
		assert_float(damage).is_equal_approx(_expected(INTENSITY, {}), EPSILON)


func test_resistance_scales_the_hit_by_one_minus_the_resist() -> void:
	var enemy := _hostile_at("enemy:resist", CELL)
	_heat_at(CELL, INTENSITY)
	var cases := [
		[{"heat": 0.5}, 0.5],
		[{"heat": -0.5}, 1.5],
		[{"heat": 1.0}, 0.0],
		[{}, 1.0],
		[{"chill": 0.5}, 1.0],
	]
	for row: Array in cases:
		enemy.hp = enemy.hp_max
		enemy.resist = row[0]
		HazardTick.after_beat(_arena)
		(
			assert_float(enemy.hp_max - enemy.hp)
			. override_failure_message("resist %s" % str(row[0]))
			. is_equal_approx(_expected(INTENSITY, {}) * float(row[1]), EPSILON)
		)


## D-EXHAUST (#1171): a hazard tick takes HP, after resistance, from a hostile and
## the player alike, and adds no exhaustion to either. Each hit is asserted first.
func test_a_hazard_tick_adds_no_exhaustion_to_a_hostile_or_the_player() -> void:
	var enemy := _hostile_at("enemy:tired", CELL)
	enemy.resist = {"heat": 0.5}
	_player.hp_max = TestSupport.ROOMY_CEILING
	_player.hp = TestSupport.ROOMY_CEILING
	_player.global_position = TestSupport.cell_center(CELL + Vector2i.DOWN)
	_heat_at(CELL, INTENSITY)
	_heat_at(CELL + Vector2i.DOWN, INTENSITY)
	HazardTick.after_beat(_arena)
	var taken := enemy.hp_max - enemy.hp
	assert_float(taken).is_greater(0.0)
	assert_float(taken).is_equal_approx(_expected(INTENSITY, {"heat": 0.5}), EPSILON)
	assert_float(enemy.exhaustion_component.current).is_equal_approx(0.0, EPSILON)
	assert_float(TestSupport.ROOMY_CEILING - _player.hp).is_greater(0.0)
	assert_float(_player.exhaustion_component.current).is_equal_approx(0.0, EPSILON)


# --- Beat and cell rules -----------------------------------------------------


func test_one_call_is_one_tick_and_each_decision_is_one_more() -> void:
	var target := _hostile_at("enemy:observed", AWAY + Vector2i.DOWN)
	_player.hp_max = TestSupport.ROOMY_CEILING
	_player.hp = TestSupport.ROOMY_CEILING
	_player.global_position = TestSupport.cell_center(CELL)
	_heat_at(CELL, INTENSITY)
	var hit := _expected(INTENSITY, {})

	# Reading the cell is not a beat.
	WorldReader.read(_player)
	_arena.floor_overlay.cell_at(_player.global_position)
	assert_float(_player.hp).is_equal(TestSupport.ROOMY_CEILING)

	HazardTick.after_beat(_arena)
	assert_float(TestSupport.ROOMY_CEILING - _player.hp).is_equal_approx(hit, EPSILON)

	var beats_before := _arena.turn_index
	TestSupport.resolve_turn_consuming_decisions(_arena, target, 2)

	assert_int(_arena.turn_index - beats_before).is_equal(2)
	assert_float(TestSupport.ROOMY_CEILING - _player.hp).is_equal_approx(3.0 * hit, EPSILON)


func test_a_neighbouring_cell_takes_nothing() -> void:
	var beside := _hostile_at("enemy:beside", CELL + Vector2i.RIGHT)
	var on := _hostile_at("enemy:on", CELL)
	_heat_at(CELL, INTENSITY)

	HazardTick.after_beat(_arena)

	assert_float(beside.hp).is_equal(beside.hp_max)
	assert_float(on.hp).is_less(on.hp_max)


## Expiry is the overlay's own lazy read (`now >= expires_at_tick` is expired).
func test_an_expired_cell_takes_nothing_and_expiry_is_now_at_or_past() -> void:
	var enemy := _hostile_at("enemy:expiry", CELL)
	_heat_at(CELL, INTENSITY, 10)

	TestSupport.set_tick(_arena, 11)
	HazardTick.after_beat(_arena)
	assert_float(enemy.hp).is_equal(enemy.hp_max)

	TestSupport.set_tick(_arena, 10)
	HazardTick.after_beat(_arena)
	assert_float(enemy.hp).is_equal(enemy.hp_max)

	TestSupport.set_tick(_arena, 9)
	HazardTick.after_beat(_arena)
	assert_float(enemy.hp_max - enemy.hp).is_equal_approx(_expected(INTENSITY, {}), EPSILON)


func test_an_ambient_baseline_never_expires_and_applies_everywhere() -> void:
	_arena.build_floor(TestSupport.overlay_floor_doc(_heat))
	var enemy := _hostile_at("enemy:ambient", Vector2i(-200, 150))
	TestSupport.set_tick(_arena, 1_000_000)

	HazardTick.after_beat(_arena)

	assert_float(enemy.hp_max - enemy.hp).is_equal_approx(_expected(INTENSITY, {}), EPSILON)


## A cell a `shape` effect wrote (RFC 0012 B9) is a hazard like any other. The
## shape rides the dodge that casts it, and that dodge's own beat is the first
## tick: `ShapeCast.after_resolution` runs before `Arena.on_turn_consumed`.
func test_a_shape_written_cell_applies_on_the_casting_beat() -> void:
	_player.hp_max = TestSupport.ROOMY_CEILING
	_player.hp = TestSupport.ROOMY_CEILING
	_player.global_position = TestSupport.cell_center(CELL)
	(
		assert_bool(TestSupport.grant_to(_player, [TestSupport.make_shape_effect()], "skill:shape"))
		. is_true()
	)
	TestSupport.prime_dodge_burst(_player)
	assert_float(_player.hp).is_equal(TestSupport.ROOMY_CEILING)

	TestSupport.resolve_dodge(_player)

	assert_int(_arena.floor_overlay.stored_count()).is_greater(0)
	var written := _arena.floor_overlay.intensity_at(_player.global_position)
	assert_int(written).is_greater(0)
	assert_float(TestSupport.ROOMY_CEILING - _player.hp).is_equal_approx(
		_expected(written, {}), EPSILON
	)


func test_dark_light_and_unknown_types_deal_nothing() -> void:
	var bodies: Array[EnemySquare] = []
	var types := ["dark", "light", "plasma"]
	for index: int in types.size():
		var cell := CELL + Vector2i(index, 0)
		bodies.append(_hostile_at("enemy:%s" % types[index], cell))
		_arena.floor_overlay.write_cells(
			[cell], str(types[index]), SCORCHING, FloorOverlay.NO_EXPIRY
		)

	HazardTick.after_beat(_arena)

	for body: EnemySquare in bodies:
		assert_float(body.hp).override_failure_message(body.actor_id).is_equal(body.hp_max)
		assert_array(body.stat_modifiers).is_empty()


# --- Which bodies --------------------------------------------------------------


func test_a_downed_player_and_a_dead_hostile_are_skipped() -> void:
	_player.global_position = TestSupport.cell_center(CELL)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var fallen := _hostile_at("enemy:fallen", CELL)
	fallen.hp = 0.0
	_heat_at(CELL, SCORCHING)

	HazardTick.after_beat(_arena)

	assert_float(_player.hp).is_equal(0.0)
	assert_int(_player.downing_ordinal).is_equal(1)
	assert_int(_downed_recorder.frames.size()).is_equal(1)
	assert_float(fallen.hp).is_equal(0.0)
	assert_str(fallen.last_killer_id).is_empty()
	assert_array(_death_recorder.frames).is_empty()


func test_two_bodies_on_one_cell_each_take_one_tick() -> void:
	var first := _hostile_at("enemy:first", CELL)
	var second := _hostile_at("enemy:second", CELL)
	_heat_at(CELL, INTENSITY)

	HazardTick.after_beat(_arena)

	for body: EnemySquare in [first, second]:
		assert_float(body.hp_max - body.hp).is_equal_approx(_expected(INTENSITY, {}), EPSILON)


func test_a_body_that_left_the_cell_takes_nothing() -> void:
	var enemy := _hostile_at("enemy:walker", CELL)
	_heat_at(CELL, INTENSITY)
	HazardTick.after_beat(_arena)
	var after_one := enemy.hp

	enemy.global_position = TestSupport.cell_center(CELL + Vector2i(3, 3))
	HazardTick.after_beat(_arena)

	assert_float(enemy.hp).is_equal(after_one)


## R6c: an idle-protected body is out of reach (D-ORDER, #635), so the
## environment does not wear down a player who cannot decide; it resumes taking
## ticks the beat after release.
func test_an_idle_protected_player_is_skipped_until_released() -> void:
	_player.global_position = TestSupport.cell_center(CELL)
	_heat_at(CELL, INTENSITY)
	_player.turn_idle_protected = true

	HazardTick.after_beat(_arena)
	assert_float(_player.hp).is_equal(_player.hp_max)

	_player.turn_idle_protected = false
	HazardTick.after_beat(_arena)
	assert_float(_player.hp_max - _player.hp).is_equal_approx(_expected(INTENSITY, {}), EPSILON)


# --- Event and clock -----------------------------------------------------------


func test_a_tick_emits_no_event() -> void:
	_hostile_at("enemy:silent", CELL)
	_player.global_position = TestSupport.cell_center(CELL)
	_heat_at(CELL, INTENSITY)
	var before := EventSink.events().duplicate(true)

	HazardTick.after_beat(_arena)

	assert_array(EventSink.events()).is_equal(before)


func test_a_non_authority_arena_applies_nothing() -> void:
	var enemy := _hostile_at("enemy:replica", CELL)
	_heat_at(CELL, INTENSITY)
	_arena.set_multiplayer_authority(2)

	HazardTick.after_beat(_arena)
	# Back to the offline authority before any frame runs a peer-only path.
	_arena.set_multiplayer_authority(1)

	assert_float(enemy.hp).is_equal(enemy.hp_max)
	assert_array(enemy.stat_modifiers).is_empty()


func test_a_null_arena_or_a_freed_overlay_ticks_without_error() -> void:
	var enemy := _hostile_at("enemy:bare", CELL)
	_heat_at(CELL, INTENSITY)
	_arena.get_node("FloorOverlay").free()

	HazardTick.after_beat(null)
	HazardTick.after_beat(_arena)

	assert_float(enemy.hp).is_equal(enemy.hp_max)


# --- Persona floor (R2) -------------------------------------------------------


## The persona-backed hostile here sets `persona_id` on an `EnemySquare`, which
## production never builds (persona bodies are NPCs); it pins the floor on the
## field the rule names, whatever body carries it.
func test_a_persona_hostile_on_a_lethal_cell_is_floored_at_one_hp() -> void:
	var persona := _persona_hostile("enemy:persona", CELL)
	persona.hp = 3.0
	_heat_at(CELL, SCORCHING)

	HazardTick.after_beat(_arena)

	assert_float(persona.hp).is_equal(HazardTick.PERSONA_FLOOR_HP)
	assert_array(_death_recorder.frames).is_empty()
	assert_bool(_arena.game_over._dying_non_players.has(persona)).is_false()
	assert_bool(persona.is_targetable()).is_true()
	assert_str(persona.last_killer_id).is_empty()

	HazardTick.after_beat(_arena)
	HazardTick.after_beat(_arena)
	assert_float(persona.hp).is_equal(HazardTick.PERSONA_FLOOR_HP)


func test_a_persona_body_at_or_below_the_floor_takes_nothing_and_is_never_raised() -> void:
	var persona := _persona_hostile("enemy:persona", CELL)
	persona.hp = 0.5
	persona.exhaustion_component.current = 0.0
	_heat_at(CELL, SCORCHING)

	HazardTick.after_beat(_arena)

	assert_float(persona.hp).is_equal(0.5)
	assert_float(persona.exhaustion_component.current).is_equal(0.0)
	assert_array(_riders(persona)).has_size(1)


func test_a_persona_npc_is_floored_the_same_way() -> void:
	var npc := TestSupport.add_npc_to_arena(
		_arena,
		"npc:%s" % PERSONA_ID,
		TestSupport.cell_center(CELL),
		TestSupport.make_persona(PERSONA_ID, "Ilse")
	)
	npc.hp = 2.0
	_heat_at(CELL, SCORCHING)

	HazardTick.after_beat(_arena)

	assert_float(npc.hp).is_equal(HazardTick.PERSONA_FLOOR_HP)
	assert_array(_death_recorder.frames).is_empty()
	assert_bool(npc.is_targetable()).is_true()


func test_a_non_persona_hostile_on_the_same_cell_dies_normally() -> void:
	var anonymous := _hostile_at(ROAMING_ID, CELL)
	anonymous.hp = LAST_LEGS
	_heat_at(CELL, SCORCHING)

	HazardTick.after_beat(_arena)

	assert_float(anonymous.hp).is_equal(0.0)
	assert_bool(_arena.game_over._dying_non_players.has(anonymous)).is_true()
	assert_str(anonymous.last_killer_id).is_equal(HazardTick.source_id(_heat_type))
	# A hostile the tick kills holds no rider (`deal` attaches only to a body left standing).
	assert_array(anonymous.stat_modifiers).is_empty()


func test_a_player_is_never_floored() -> void:
	_player.global_position = TestSupport.cell_center(CELL)
	_player.hp_max = TestSupport.ROOMY_CEILING
	_player.hp = LAST_LEGS
	_heat_at(CELL, SCORCHING)

	HazardTick.after_beat(_arena)

	assert_str(_player.persona_id).is_empty()
	assert_float(_player.hp).is_equal(0.0)
	assert_bool(_player.is_downed).is_true()


# --- Attribution (R3) ----------------------------------------------------------


func test_a_hazard_source_is_named_and_recognised() -> void:
	assert_str(HazardTick.source_id(_heat_type)).is_equal("hazard:heat")
	assert_bool(HazardTick.is_source(HazardTick.source_id(_heat_type))).is_true()
	assert_bool(HazardTick.is_source(HazardTick.source_id("chill"))).is_true()
	for other: String in ["", "player:1", "npc:%s" % PERSONA_ID, ROAMING_ID]:
		assert_bool(HazardTick.is_source(other)).override_failure_message(other).is_false()


## The operator's correction to R3: a hazard kill of a non-persona hostile pays
## the same run-wide XP as any defeat, once, through the once-per-defeat ledger,
## and heals nobody, since no `PlayerActor` landed the blow.
func test_a_hazard_kill_pays_the_defeat_xp_once_and_heals_nobody() -> void:
	_arena.run_state.start_run(20260924)
	var anonymous := _hostile_at(ROAMING_ID, CELL)
	anonymous.hp = LAST_LEGS
	_player.hp = 50.0
	_heat_at(CELL, SCORCHING)
	var xp_before := _arena.run_state.total_experience
	var gain := (
		RunState.DEFEAT_XP_BASE
		+ (_arena.floor_index + anonymous.tier) * RunState.DEFEAT_XP_FLOOR_STEP
	)

	await assert_error(func() -> void: HazardTick.after_beat(_arena)).is_success()

	assert_str(anonymous.last_killer_id).is_equal(HazardTick.source_id(_heat_type))
	assert_int(_arena.run_state.total_experience - xp_before).is_equal(gain)
	assert_float(_player.hp).is_equal(50.0)
	assert_bool(_arena.game_over._dying_non_players.has(anonymous)).is_true()
	# B2 (#799): a hostile's death is reported, whoever landed it.
	assert_int(_death_recorder.frames.size()).is_equal(1)
	# A replicated or repeated death of the same body pays nothing more.
	var again := _arena.run_state._record_hostile_defeat(
		anonymous, _arena.floor_index, false, _arena.actor_for_id(anonymous.last_killer_id)
	)
	assert_int(again).is_equal(0)
	assert_int(_arena.run_state.total_experience - xp_before).is_equal(gain)
	assert_float(_player.hp).is_equal(50.0)


## RFC 0013 B2 (#799): a hazard kill of an anonymous hostile reports its death
## like any other. A hazard is not a verb, so the frame says `strike` (the
## `KillingBlow` default), the hazard's type and the `hazard:` killer that tells
## the two cases apart; the overkill is the tick over the HP it found.
func test_a_hazard_kill_of_an_anonymous_hostile_sends_a_frame() -> void:
	var anonymous := _hostile_at(ROAMING_ID, CELL)
	anonymous.hp = LAST_LEGS
	_heat_at(CELL, SCORCHING)

	HazardTick.after_beat(_arena)

	assert_int(_death_recorder.frames.size()).is_equal(1)
	if _death_recorder.frames.size() != 1:
		return
	var frame: Dictionary = _death_recorder.frames[0]
	assert_str(str(frame["actor"])).is_equal(ROAMING_ID)
	assert_str(str(frame["killer"])).is_equal(HazardTick.source_id(_heat_type))
	assert_str(str(frame.get(ContractVocabulary.EVENT_VERB_FIELD, ""))).is_equal(VerbParams.STRIKE)
	assert_str(str(frame.get(ContractVocabulary.DAMAGE_TYPE_FIELD, ""))).is_equal(_heat_type)
	assert_float(float(frame.get(ContractVocabulary.OVERKILL_FIELD, 0.0))).is_equal_approx(
		_expected(SCORCHING, {}) / LAST_LEGS, EPSILON
	)
	assert_array(ContractLoader.validate("death", frame)).is_empty()
	var message := {"type": "death", "seq": 1, "payload": frame}
	assert_array(ContractLoader.validate("link_message", message)).is_empty()


func test_a_player_downed_by_a_hazard_sends_a_valid_downed_frame() -> void:
	_player.global_position = TestSupport.cell_center(CELL)
	_player.hp_max = TestSupport.ROOMY_CEILING
	_player.hp = LAST_LEGS
	_heat_at(CELL, SCORCHING)

	HazardTick.after_beat(_arena)

	assert_bool(_player.is_downed).is_true()
	assert_int(_player.downing_ordinal).is_equal(1)
	assert_int(_downed_recorder.frames.size()).is_equal(1)
	var frame: Dictionary = _downed_recorder.frames[0]
	assert_str(str(frame["downed_by"])).is_equal(HazardTick.source_id(_heat_type))
	assert_array(ContractLoader.validate("downed", frame)).is_empty()
	var wrapped := {"type": "downed", "seq": 1, "payload": frame}
	assert_array(ContractLoader.validate("link_message", wrapped)).is_empty()


func test_a_player_killed_by_a_hazard_sends_a_valid_death_frame() -> void:
	_arena.run_state.start_run(20260924)
	_player.global_position = TestSupport.cell_center(CELL)
	_player.hp_max = TestSupport.ROOMY_CEILING
	_player.hp = LAST_LEGS
	_heat_at(CELL, SCORCHING)
	HazardTick.after_beat(_arena)
	assert_bool(_player.is_downed).is_true()

	_arena.turn_controller.request_downed_action(_player.actor_id, DownedResolver.LET_GO)

	assert_bool(_player.is_dead).is_true()
	assert_int(_death_recorder.frames.size()).is_equal(1)
	var frame: Dictionary = _death_recorder.frames[0]
	assert_str(str(frame["killer"])).is_equal(HazardTick.source_id(_heat_type))
	assert_array(ContractLoader.validate(ContractLinkChecks.TYPE_DEATH, frame)).is_empty()
	var wrapped := {"type": ContractLinkChecks.TYPE_DEATH, "seq": 1, "payload": frame}
	assert_array(ContractLoader.validate("link_message", wrapped)).is_empty()


# --- Replay and ctx.hp_pct (R6b) -------------------------------------------------


func test_a_heat_floor_replays_to_the_same_events_and_tick() -> void:
	var first := _replay(TestSupport.overlay_floor_doc(_heat))
	var second := _replay(TestSupport.overlay_floor_doc(_heat))

	assert_array(first["events"]).is_not_empty()
	assert_array(second["events"]).is_equal(first["events"])
	assert_int(int(second["tick"])).is_equal(int(first["tick"]))


func test_a_heat_ambient_wears_down_the_player_and_its_event_ctx() -> void:
	var plain := _replay(TestSupport.overlay_floor_doc(null))
	var heated := _replay(TestSupport.overlay_floor_doc(_heat))

	assert_float(float(heated["hp"])).is_less(float(heated["hp_max"]))
	assert_float(float(plain["hp"])).is_equal(float(plain["hp_max"]))
	var plain_ctx: Dictionary = (plain["events"] as Array)[-1]["ctx"]
	var heated_ctx: Dictionary = (heated["events"] as Array)[-1]["ctx"]
	assert_float(float(heated_ctx["hp_pct"])).is_less(float(plain_ctx["hp_pct"]))


# --- A hazard death inside the real turn flow (operator note 1) -----------------


## A hostile the hazard kills mid-fight is left as a strike-killed hostile is:
## `_resolve_pending_attacks` and `_prepare_attacks` skip it, so the queue and
## the next actor stay consistent across the next decision.
func test_a_hazard_kill_mid_fight_leaves_the_queue_and_next_actor_consistent() -> void:
	var turns := _fight_with_player_at(AWAY)
	var doomed := _hostile_at(ROAMING_ID, AWAY + Vector2i.RIGHT)
	doomed.process_mode = Node.PROCESS_MODE_DISABLED
	doomed.hp = LAST_LEGS
	var standing := _hostile_at("enemy:standing", AWAY + Vector2i.DOWN)
	standing.process_mode = Node.PROCESS_MODE_DISABLED
	_heat_at(AWAY + Vector2i.RIGHT, SCORCHING)
	turns._begin_or_join_battle(_player)
	assert_object(turns._turn_player).is_same(_player)

	_player.verb_controller.resolve("observe", {"target": standing})

	assert_float(doomed.hp).is_equal(0.0)
	assert_str(doomed.last_killer_id).is_equal(HazardTick.source_id(_heat_type))
	assert_bool(_arena.game_over._dying_non_players.has(doomed)).is_true()
	await TestSupport.advance_one_physics_frame(self)
	_assert_queue(turns, [_player])
	var turn_before := turns.turn_index

	_player.verb_controller.resolve("observe", {"target": standing})

	assert_int(turns.turn_index).is_equal(turn_before + 1)
	_assert_queue(turns, [_player])
	assert_bool(turns._pending_attacks.has(doomed)).is_false()


## A player the hazard downs mid-fight on the verb path is downed after the queue
## rotated (`Arena.on_turn_consumed` runs after `player_action_resolved`), so it
## holds the front for one frame; the authority's next `_physics_process` sweep
## drops it and ends the fight, its prepared tells cancelled.
func test_a_player_downed_on_the_verb_path_leaves_the_fight_after_one_frame() -> void:
	var turns := _fight_with_player_at(CELL)
	var enemy := _hostile_at("enemy:near", CELL + Vector2i(3, 0))
	enemy.process_mode = Node.PROCESS_MODE_DISABLED
	TestSupport.place_at_edge_gap(enemy, _player, 20.0)
	_player.hp = LAST_LEGS
	_heat_at(CELL, SCORCHING)
	turns._begin_or_join_battle(_player)
	assert_object(turns._turn_player).is_same(_player)

	# A dodge, so the hostile's own tell cannot down the body before the hazard.
	TestSupport.resolve_dodge(_player)

	assert_bool(_player.is_downed).is_true()
	assert_str(_player.downed_by).is_equal(HazardTick.source_id(_heat_type))
	assert_object(turns._turn_player).is_same(_player)
	await TestSupport.advance_one_physics_frame(self)
	_assert_queue(turns, [])


## The same on the move path: `_finish_player_move` runs the beat before it
## prepares the next player's tells.
func test_a_player_downed_on_the_move_path_leaves_the_fight_after_one_frame() -> void:
	var turns := _fight_with_player_at(CELL)
	var enemy := _hostile_at("enemy:near", CELL + Vector2i(3, 0))
	enemy.process_mode = Node.PROCESS_MODE_DISABLED
	TestSupport.place_at_edge_gap(enemy, _player, 150.0)
	_player.hp = LAST_LEGS
	_heat_at(CELL, SCORCHING)
	turns._begin_or_join_battle(_player)
	assert_object(turns._turn_player).is_same(_player)

	turns.pass_player_turn(_player)

	assert_bool(_player.is_downed).is_true()
	assert_str(_player.downed_by).is_equal(HazardTick.source_id(_heat_type))
	await TestSupport.advance_one_physics_frame(self)
	_assert_queue(turns, [])


## Two players, the deciding one downed by the hazard on the move path: the
## other's turn is open at once, and the frame sweep leaves it alone at the front.
func test_a_downed_co_op_player_drops_out_and_the_other_keeps_the_turn() -> void:
	var turns := _fight_with_player_at(CELL)
	var behind := TestSupport.add_player_to_arena(self, _arena, "player:behind")
	behind.global_position = TestSupport.cell_center(CELL + Vector2i(0, 2))
	var enemy := _hostile_at("enemy:near", CELL + Vector2i(3, 0))
	enemy.process_mode = Node.PROCESS_MODE_DISABLED
	TestSupport.place_at_edge_gap(enemy, _player, 150.0)
	_player.hp = LAST_LEGS
	_heat_at(CELL, SCORCHING)
	turns._begin_or_join_battle(_player)
	turns._begin_or_join_battle(behind)
	assert_object(turns._turn_player).is_same(_player)

	turns.pass_player_turn(_player)

	assert_bool(_player.is_downed).is_true()
	assert_object(turns._turn_player).is_same(behind)
	await TestSupport.advance_one_physics_frame(self)
	_assert_queue(turns, [behind])


# --- Riders (RFC 0014 B2) ------------------------------------------------------


func test_a_heat_or_chill_cell_attaches_one_rider_on_the_tables_attribute() -> void:
	var index := 0
	for type: String in ["heat", "chill"]:
		var cell := CELL + Vector2i(index, 0)
		var enemy := _hostile_at("enemy:rider:%s" % type, cell)
		_type_at(cell, type, INTENSITY)
		index += 1

		HazardTick.after_beat(_arena)

		var riders := _riders(enemy)
		assert_array(riders).override_failure_message(type).has_size(1)
		if riders.size() != 1:
			return
		var rider: Dictionary = riders[0]
		assert_str(str(rider["skill"])).is_equal("rider:%s" % type)
		assert_str(str(rider["target"])).is_equal("attr.%s" % RIDER_ATTR[type])
		assert_float(float(rider["delta"])).is_equal_approx(
			_rider_delta(type, INTENSITY, {}), EPSILON
		)
		assert_int(int(rider["until_turn"])).is_equal(enemy.turns_taken + 3)


func test_a_standing_body_holds_one_rider_that_refreshes_each_beat() -> void:
	var enemy := _roomy_hostile("enemy:standing", CELL)
	_type_at(CELL, "chill", INTENSITY)
	var clock := TimelineClock.new()

	for beat in 5:
		clock.advance(enemy)
		HazardTick.after_beat(_arena)

		var riders := _riders(enemy)
		assert_array(riders).override_failure_message("beat %d" % beat).has_size(1)
		assert_array(enemy.stat_modifiers).has_size(1)
		assert_int(int(riders[0]["until_turn"])).is_equal(enemy.turns_taken + 3)
		assert_float(float(riders[0]["delta"])).is_equal_approx(
			_rider_delta("chill", INTENSITY, {}), EPSILON
		)


func test_the_rider_lapses_its_vector_turns_after_the_body_leaves_the_cell() -> void:
	var enemy := _roomy_hostile("enemy:lapse", CELL)
	_type_at(CELL, "chill", INTENSITY)
	var base := ActorAttributes.effective(enemy, "dex")
	HazardTick.after_beat(_arena)
	assert_float(ActorAttributes.effective(enemy, "dex")).is_less(base)
	enemy.global_position = TestSupport.cell_center(AWAY + Vector2i.LEFT)
	var clock := TimelineClock.new()

	clock.advance(enemy)
	clock.advance(enemy)
	assert_array(enemy.stat_modifiers).has_size(1)
	clock.advance(enemy)

	assert_array(enemy.stat_modifiers).is_empty()
	assert_float(ActorAttributes.effective(enemy, "dex")).is_equal(base)


func test_a_weaker_cell_keeps_the_larger_strength_and_a_second_type_coexists() -> void:
	var enemy := _roomy_hostile("enemy:stack", CELL)
	_type_at(CELL, "chill", SCORCHING)
	_type_at(CELL + Vector2i.RIGHT, "chill", 20)
	_type_at(CELL + Vector2i(2, 0), "heat", INTENSITY)
	var strong := _rider_delta("chill", SCORCHING, {})
	HazardTick.after_beat(_arena)
	enemy.global_position = TestSupport.cell_center(CELL + Vector2i.RIGHT)
	TimelineClock.new().advance(enemy)

	HazardTick.after_beat(_arena)

	assert_array(enemy.stat_modifiers).has_size(1)
	assert_float(float(enemy.stat_modifiers[0]["delta"])).is_equal_approx(strong, EPSILON)
	assert_int(int(enemy.stat_modifiers[0]["until_turn"])).is_equal(enemy.turns_taken + 3)
	enemy.global_position = TestSupport.cell_center(CELL + Vector2i(2, 0))

	HazardTick.after_beat(_arena)

	assert_array(enemy.stat_modifiers).has_size(2)
	assert_str(str(enemy.stat_modifiers[0]["skill"])).is_equal("rider:chill")
	assert_str(str(enemy.stat_modifiers[1]["skill"])).is_equal("rider:heat")


func test_resistance_weakens_the_rider_and_full_resistance_attaches_none() -> void:
	var enemy := _roomy_hostile("enemy:resist:rider", CELL)
	_heat_at(CELL, INTENSITY)
	var unresisted := _rider_delta("heat", INTENSITY, {})
	for row: Array in [[0.5, 0.5], [-0.5, 1.5]]:
		enemy.stat_modifiers = []
		enemy.resist = {"heat": row[0]}

		HazardTick.after_beat(_arena)

		assert_array(_riders(enemy)).has_size(1)
		assert_float(float(enemy.stat_modifiers[0]["delta"])).is_equal_approx(
			unresisted * float(row[1]), EPSILON
		)
	enemy.stat_modifiers = []
	enemy.resist = {"heat": 1.0}
	var hp_before := enemy.hp

	HazardTick.after_beat(_arena)

	assert_float(enemy.hp).is_equal(hp_before)
	assert_array(enemy.stat_modifiers).is_empty()


func test_strength_for_is_the_multiplier_part_of_damage_for() -> void:
	assert_float(HazardTick.strength_for(50, {}, "heat")).is_equal(0.5)
	for intensity: int in [1, 20, 50, 100]:
		for resist: Dictionary in [{}, {"heat": 0.5}, {"heat": -0.5}, {"heat": 1.0}]:
			assert_float(HazardTick.damage_for(intensity, resist, "heat")).is_equal_approx(
				HazardTick.HAZARD_BASE_DAMAGE * HazardTick.strength_for(intensity, resist, "heat"),
				EPSILON
			)
	var enemy := _roomy_hostile("enemy:half", CELL)
	_heat_at(CELL, 50)

	HazardTick.after_beat(_arena)

	# The S1 vector `heat_hazard_half`.
	assert_float(float(enemy.stat_modifiers[0]["delta"])).is_equal(-1.5)


## R1: a floored persona takes no damage past the floor and still holds a fresh
## rider each beat, since the tick landed.
func test_a_floored_persona_refreshes_the_rider_each_beat() -> void:
	var persona := _persona_hostile("enemy:persona:rider", CELL)
	persona.hp = 3.0
	_heat_at(CELL, SCORCHING)
	var clock := TimelineClock.new()

	for beat in 3:
		clock.advance(persona)
		HazardTick.after_beat(_arena)

		assert_float(persona.hp).is_equal(HazardTick.PERSONA_FLOOR_HP)
		assert_array(persona.stat_modifiers).override_failure_message("beat %d" % beat).has_size(1)
		assert_int(int(persona.stat_modifiers[0]["until_turn"])).is_equal(persona.turns_taken + 3)


## R6: `TimelineClock` never advances an NPC, so its rider never lapses.
func test_a_plain_npc_holds_the_rider_and_nothing_lapses_it() -> void:
	var npc := TestSupport.add_npc_to_arena(_arena, "npc:plain", TestSupport.cell_center(CELL))
	npc.hp_max = TestSupport.ROOMY_CEILING
	npc.hp = TestSupport.ROOMY_CEILING
	_heat_at(CELL, INTENSITY)

	for beat in 3:
		HazardTick.after_beat(_arena)

	assert_array(npc.stat_modifiers).has_size(1)
	assert_int(npc.turns_taken).is_equal(0)
	assert_int(int(npc.stat_modifiers[0]["until_turn"])).is_equal(3)


## Shock's rider is a delay (B3, #948): the tick pushes the hostile's `next_at` by
## the delay its strength gives and writes no modifier.
func test_a_shock_cell_deals_damage_and_delays_the_hostile_without_a_modifier() -> void:
	var enemy := _hostile_at("enemy:shock", CELL)
	_type_at(CELL, "shock", INTENSITY)
	var ticks := int(
		BlowRider.rider_for("shock", HazardTick.strength_for(INTENSITY, {}, "shock"))["ticks"]
	)

	HazardTick.after_beat(_arena)

	assert_float(enemy.hp).is_less(enemy.hp_max)
	assert_array(enemy.stat_modifiers).is_empty()
	assert_int(enemy.next_at).is_equal(_arena.now_tick() + ticks)


## R5: each decision is a beat, so two players double the ticks and the hp loss,
## but a refresh is a refresh: one entry, one strength, not two or six.
func test_co_op_doubles_the_beats_and_hp_loss_but_the_rider_does_not_stack() -> void:
	var second := TestSupport.add_player_to_arena(self, _arena, "player:peer2")
	second.global_position = TestSupport.cell_center(AWAY + Vector2i.LEFT)
	var enemy := _roomy_hostile("enemy:coop", CELL)
	_type_at(CELL, "chill", INTENSITY)

	for decision in 3:
		for player: PlayerActor in [_player, second]:
			_arena.on_turn_consumed(player)

	assert_float(enemy.hp_max - enemy.hp).is_equal_approx(
		6.0 * HazardTick.damage_for(INTENSITY, {}, "chill"), EPSILON
	)
	assert_array(enemy.stat_modifiers).has_size(1)
	assert_float(float(enemy.stat_modifiers[0]["delta"])).is_equal_approx(
		_rider_delta("chill", INTENSITY, {}), EPSILON
	)
	assert_int(int(enemy.stat_modifiers[0]["until_turn"])).is_equal(enemy.turns_taken + 3)


func test_each_co_op_player_standing_on_the_cell_holds_its_own_single_rider() -> void:
	var second := TestSupport.add_player_to_arena(self, _arena, "player:peer2")
	var players: Array[PlayerActor] = [_player, second]
	for player: PlayerActor in players:
		player.global_position = TestSupport.cell_center(CELL)
		player.hp_max = TestSupport.ROOMY_CEILING
		player.hp = TestSupport.ROOMY_CEILING
	_type_at(CELL, "chill", INTENSITY)

	for decision in 2:
		for player: PlayerActor in players:
			_arena.on_turn_consumed(player)

	for player: PlayerActor in players:
		assert_array(_riders(player)).override_failure_message(player.actor_id).has_size(1)
		assert_float(float(player.stat_modifiers[0]["delta"])).is_equal_approx(
			_rider_delta("chill", INTENSITY, {}), EPSILON
		)
		assert_int(int(player.stat_modifiers[0]["until_turn"])).is_equal(player.turns_taken + 3)


func _assert_queue(turns: TurnBasedCombat, expected: Array) -> void:
	assert_array(turns._turn_queue).is_equal(expected)
	if expected.is_empty():
		assert_object(turns._turn_player).is_null()
	else:
		assert_object(turns._turn_player).is_same(expected[0])
	assert_int(turns.phase).is_equal(TurnBasedCombat.Phase.PLAYER)
	if expected.is_empty():
		assert_array(turns._pending_attacks).is_empty()


## The turn clock on and the player at `cell` with a roomy ceiling, so a downing
## opens the panel rather than a death.
func _fight_with_player_at(cell: Vector2i) -> TurnBasedCombat:
	var turns := _arena.turn_controller
	turns.enabled = true
	_player.hp_max = TestSupport.ROOMY_CEILING
	_player.hp = TestSupport.ROOMY_CEILING
	_player.global_position = TestSupport.cell_center(cell)
	return turns


func _hostile_at(actor_id: String, cell: Vector2i) -> EnemySquare:
	return TestSupport.add_enemy_to_arena(_arena, actor_id, TestSupport.cell_center(cell))


func _persona_hostile(actor_id: String, cell: Vector2i) -> EnemySquare:
	var enemy := _hostile_at(actor_id, cell)
	enemy.persona_id = PERSONA_ID
	enemy.persona_name = "Ilse"
	return enemy


func _heat_at(cell: Vector2i, intensity: int, expires := FloorOverlay.NO_EXPIRY) -> void:
	assert_int(_arena.floor_overlay.write_cells([cell], "heat", intensity, expires)).is_equal(1)


func _type_at(cell: Vector2i, type: String, intensity: int) -> void:
	var written := _arena.floor_overlay.write_cells([cell], type, intensity, FloorOverlay.NO_EXPIRY)
	assert_int(written).is_equal(1)


## A hostile no number of ticks in a case can kill.
func _roomy_hostile(actor_id: String, cell: Vector2i) -> EnemySquare:
	var enemy := _hostile_at(actor_id, cell)
	enemy.hp_max = TestSupport.ROOMY_CEILING
	enemy.hp = TestSupport.ROOMY_CEILING
	return enemy


## The `rider:` entries `body` holds.
func _riders(body: Actor) -> Array:
	return body.stat_modifiers.filter(
		func(entry: Variant) -> bool:
			return str((entry as Dictionary)["skill"]).begins_with(BlowRider.RIDER_SKILL_PREFIX)
	)


## The rider delta a tick at `intensity` leaves on a body with `resist`, from the
## production constants and not through `HazardTick.strength_for`: the table's base
## times the gap of the intensity over a neutral attribute, times one minus the
## resist, clamped at the attribute floor.
func _rider_delta(type: String, intensity: int, resist: Dictionary) -> float:
	var base := float(BlowRider.ATTR_MAGNITUDES[type]["base_delta"])
	var share := GapCurve.gap(float(intensity), ActorAttributes.NEUTRAL)
	return maxf(StatModifiers.ATTR_ADD_MIN, -(base * share * (1.0 - float(resist.get(type, 0.0)))))


## The R1 formula, from the production constants: base times the gap of the
## cell's intensity over a neutral attribute, times one minus the heat resist.
func _expected(intensity: int, resist: Dictionary) -> float:
	return (
		HazardTick.HAZARD_BASE_DAMAGE
		* GapCurve.gap(float(intensity), ActorAttributes.NEUTRAL)
		* (1.0 - float(resist.get("heat", 0.0)))
	)


## An arena of its own, a player in it, the floor built and three observes spent
## against the floor's first hostile. The Event id embeds the wall clock and is
## not replay-stable, so it is dropped.
func _replay(doc: Dictionary) -> Dictionary:
	EventSink.clear()
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var player := TestSupport.add_player_to_arena(self, arena, "player:replay")
	arena.build_floor(doc)
	var target: Actor = null
	for child in arena.actors.get_children():
		if child is EnemySquare:
			target = child as Actor
			break
	TestSupport.resolve_turn_consuming_decisions(arena, target, 3)
	var events: Array = []
	for event: Dictionary in EventSink.events():
		var stable := event.duplicate(true)
		stable.erase(ContractVocabulary.EVENT_ID_FIELD)
		events.append(stable)
	EventSink.clear()
	return {
		"events": events,
		"tick": arena.turn_controller.current_tick,
		"hp": player.hp,
		"hp_max": player.hp_max,
	}
