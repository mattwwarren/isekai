extends GdUnitTestSuite

# A `shape` effect writes the floor overlay, bounded by the gap (RFC 0012 B9;
# D-SOURCE, D-OVERLAY and D-GAP are in ARCHITECTURE.md).
# A shape rides its verb: on a success the caster writes a
# Euclidean disc of cells, nearest first, scaled by `GapCurve.gap(governing
# attribute, floor resilience)`; every attempted resolution reports one
# `world_shaped` frame per shape, `cell_count` 0 when nothing was written; a hard
# refusal reports nothing. Everything runs on the authority inside
# `VerbController.resolve` (D-AUTH), so the suite drives `resolve` directly.
#
# The enemy 20 px off puts the caster in combat, so the red roll is live. The
# trigger is `dodge_burst`, primed by three dodges before the shape is granted,
# because the trigger window is the actor's already-submitted history (A3).

const PLAYER_ID := "player:shape"
const GAP_PX := 20.0
const SOURCE := "res://combat/shape_cast.gd"
## The key list and order of a dodge Event: a shape adds no Event key.
const UNTYPED_KEYS := [
	"id",
	"t_ticks",
	"actor_turn",
	"actor",
	"verb",
	"outcome",
	"target",
	"observers",
	"skills_fired",
	"ctx",
]
const SHOCK := {"damage_type": "shock", "intensity": 5}

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare
## `[kind, payload]` per Event and per frame, in the order the sink accepted them.
var _order: Array = []


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_order = []
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = TestSupport.add_player_to_arena(self, _arena, PLAYER_ID)
	_player.global_position = Vector2.ZERO
	_enemy = auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:shape", Vector2(40.0, 0.0)))
	TestSupport.place_at_edge_gap(_enemy, _player, GAP_PX)
	EventSink.event_submitted.connect(_on_event)
	EventSink.world_shaped_submitted.connect(_on_frame)


func after_test() -> void:
	EventSink.event_submitted.disconnect(_on_event)
	EventSink.world_shaped_submitted.disconnect(_on_frame)
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_disc_is_euclidean_nearest_first_ties_by_x_then_y() -> void:
	var counts := {1: 5, 2: 13, 3: 29, 5: 81, 6: 113, 12: 441}
	for radius: int in counts:
		assert_int(ShapeCast.disc(Vector2i.ZERO, radius).size()).is_equal(counts[radius])
	var center := Vector2i(3, -2)
	(
		assert_array(ShapeCast.disc(center, 1))
		. is_equal(
			[
				center,
				center + Vector2i(-1, 0),
				center + Vector2i(0, -1),
				center + Vector2i(0, 1),
				center + Vector2i(1, 0),
			]
		)
	)


func test_written_value_rounds_and_floors_at_one() -> void:
	assert_int(ShapeCast.written_value(40, 0.5)).is_equal(20)
	assert_int(ShapeCast.written_value(5, 0.5)).is_equal(3)
	assert_int(ShapeCast.written_value(40, 0.001)).is_equal(1)
	assert_int(ShapeCast.written_value(1, 0.168)).is_equal(1)


func test_a_success_writes_the_gap_scaled_disc_on_the_run_clock() -> void:
	_prime_and_grant([TestSupport.make_shape_effect()])

	var event := _cast("dodge")

	assert_str(event["outcome"]).is_equal("success")
	var center := FloorOverlay.cell_of(_player.global_position)
	var expires := int(event["t_ticks"]) + 2100
	var disc := ShapeCast.disc(center, 3)
	var rows: Array = _overlay().snapshot()["cells"]
	assert_int(rows.size()).is_equal(29)
	for row: Array in rows:
		assert_bool(disc.has(Vector2i(row[0], row[1]))).override_failure_message(str(row)).is_true()
		assert_array(row.slice(2)).is_equal(["heat", 20, expires])
	assert_that(_overlay().terrain_at(_player.global_position)).is_equal("heat")
	var frames := _frames()
	assert_array(frames).has_size(1)
	var frame: Dictionary = frames[0]
	assert_int(frame["cell_count"]).is_equal(29)
	assert_array(ContractLoader.validate("world_shaped", frame)).is_empty()
	assert_bool(frame.has("epoch")).is_false()
	assert_str(frame["actor"]).is_equal(PLAYER_ID)
	assert_int(frame["floor"]).is_equal(_arena.floor_index)


func test_low_resilience_writes_a_larger_and_more_intense_region_than_high() -> void:
	_player.attributes = {"dex": 50.0}
	_prime_and_grant([TestSupport.make_shape_effect()])

	var low := _cast_on({"resilience": 10})
	var high := _cast_on({"resilience": 90})

	assert_array(low).is_equal([81, 33])
	assert_array(high).is_equal([5, 7])
	assert_int(low[0]).is_greater(high[0])
	assert_int(low[1]).is_greater(high[1])


func test_a_stronger_caster_writes_more_against_the_same_floor() -> void:
	_prime_and_grant([TestSupport.make_shape_effect()])

	_player.attributes = {"dex": 90.0}
	var strong := _cast_on({})
	_player.attributes = {"dex": 10.0}
	var weak := _cast_on({})

	assert_array(strong).is_equal([81, 33])
	assert_array(weak).is_equal([5, 7])


## RFC 0012 B6 (operator resolution R1): the gap reads the effective attribute,
## so a live timed `attr.dex` entry casts as the `dex` it leaves, and its expiry
## gives the stored `dex` back.
func test_a_timed_attribute_modifier_narrows_the_written_disc_and_expiry_restores_it() -> void:
	_prime_and_grant([TestSupport.make_shape_effect()])
	_player.attributes = {"dex": 90.0}
	assert_array(_cast_on({})).is_equal([81, 33])
	_player.stat_modifiers = [
		{
			"skill": "skill:sap",
			"effect": 0,
			"target": "attr.dex",
			"delta": -80.0,
			"until_turn": _player.turns_taken + 1,
		}
	]

	assert_array(_cast_on({})).is_equal([5, 7])

	TimelineClock.new().advance(_player)
	assert_array(_authored_modifiers(_player)).is_empty()
	assert_array(_cast_on({})).is_equal([81, 33])


## An empty list, or an entry on an attribute that does not govern the verb,
## writes exactly what the stored attribute always wrote.
func test_an_actor_with_no_modifier_writes_byte_identically() -> void:
	_prime_and_grant([TestSupport.make_shape_effect()])
	_player.attributes = {"dex": 90.0, "str": 40.0}
	_player.stat_modifiers = []
	var bare := _cast_on({})
	var bare_rows := _rows()
	assert_float(ActorAttributes.governing_effective(_player, "dodge")).is_equal(
		ActorAttributes.governing_value(_player.attributes, "dodge")
	)
	_player.stat_modifiers = [
		{"skill": "skill:x", "effect": 0, "target": "attr.str", "delta": -5.0, "until_turn": 999}
	]

	var other := _cast_on({})

	assert_array(bare).is_equal([81, 33])
	assert_array(other).is_equal(bare)
	assert_array(_rows()).is_equal(bare_rows)


## `StatModifiers.apply` runs before `ShapeCast.after_resolution`, so a skill
## carrying both a shape and `attr.dex -5` casts its shape as `dex` 45.
func test_the_firing_cast_reads_its_own_modifier() -> void:
	var shape := TestSupport.make_shape_effect()
	var sap := {"target": "attr.dex", "op": "add", "value": -5.0, "when": null}
	sap["duration"] = {"turns": 2}
	_player.attributes = {"dex": 50.0}
	TestSupport.prime_dodge_burst(_player)
	assert_bool(TestSupport.grant_to(_player, [shape, sap], "skill:sapping")).is_true()

	var firing := _cast_on({})

	assert_int(_authored_modifiers(_player).size()).is_equal(1)
	# The modifier is still live, so the comparison cast drops it and the skill.
	SkillLedger.clear()
	_player.stat_modifiers = []
	assert_bool(TestSupport.grant_to(_player, [shape])).is_true()
	_player.attributes = {"dex": 45.0}
	assert_array(firing).is_equal(_cast_on({}))
	_player.attributes = {"dex": 50.0}
	assert_array(firing).is_not_equal(_cast_on({}))


## Not `block` or `sprint`: they are drained while held and gate on an empty pool
## rather than on their cost, a different path from every other verb.
func test_the_governing_attribute_is_the_riding_verbs() -> void:
	_player.attributes = {"dex": 90.0, "str": 10.0, "wis": 80.0, "cha": 30.0}
	var aim := {"target": _enemy}
	_enemy.disposition = 0.0

	var by_verb := {}
	for verb: String in ["dodge", "strike", "deceive", "persuade"]:
		SkillLedger.clear()
		_prime_and_grant([TestSupport.make_shape_effect({"verb": verb})])
		_overlay().end_run()
		var event := _cast(verb, aim)
		assert_str(event["outcome"]).override_failure_message(verb).is_equal("success")
		by_verb[verb] = _overlay().intensity_at(_player.global_position)

	# dex 90 gives 0.832, str 10 gives 0.168, deceive's mean of wis 80 and cha 30
	# is 55 (0.5498), and cha 30 alone gives 0.3100.
	assert_dict(by_verb).is_equal({"dodge": 33, "strike": 7, "deceive": 22, "persuade": 12})


func test_absent_resilience_reads_neutral_and_an_explicit_zero_stays_zero() -> void:
	_prime_and_grant([TestSupport.make_shape_effect()])

	assert_array(_cast_on({})).is_equal([29, 20])
	assert_array(_cast_on({"resilience": 0})).is_equal([81, 35])


func test_proficiency_scales_before_the_gap() -> void:
	TestSupport.prime_dodge_burst(_player)
	var novice := TestSupport.make_effect_skill(
		[TestSupport.make_shape_effect()], {"id": "skill:novice", "proficiency": 0}
	)
	assert_bool(SkillLedger.apply_grant(PLAYER_ID, novice)).is_true()

	var event := _cast("dodge")

	# Proficiency 0 gives radius 4, intensity 24 and 1540 ticks; then share 0.5.
	assert_int(_frames()[0]["cell_count"]).is_equal(13)
	assert_int(_overlay().intensity_at(_player.global_position)).is_equal(12)
	var row: Array = _overlay().snapshot()["cells"][0]
	assert_int(row[4]).is_equal(int(event["t_ticks"]) + 1540)


## The contrived path to acceptance line 2: a skill whose shape also raises the
## verb's cost fires against an empty pool (crouch costs 0), then makes the verb
## unaffordable, so the red roll is live and `force_red_failure` misses it.
func test_a_failed_roll_writes_nothing_and_the_event_records_the_roll() -> void:
	var raise := {
		"target": "verb.crouch.cost", "op": "add", "value": 10, "when": null, "duration": "instant"
	}
	_prime_and_grant([TestSupport.make_shape_effect({"verb": "crouch"}), raise])
	_player.cooldowns.clear()
	TestSupport.force_red_failure(_player)
	_order = []

	var event := _player.verb_controller.resolve("crouch", {})

	assert_str(event["outcome"]).is_equal("fail")
	assert_bool(event["ctx"].has("red")).is_true()
	assert_bool(event["ctx"]["red"]["success"]).is_false()
	assert_array(event["skills_fired"]).contains_exactly(["skill:shape"])
	assert_int(_overlay().stored_count()).is_equal(0)
	var frames := _frames()
	assert_array(frames).has_size(1)
	assert_int(frames[0]["cell_count"]).is_equal(0)


## The natural path: a pool that needs a roll cannot pay a skill's way either
## (the skill mana gate), so nothing is cast and only the verb's Event records the
## roll.
func test_a_failed_red_roll_fires_no_mana_skill_the_pool_cannot_pay_for() -> void:
	TestSupport.prime_dodge_burst(_player)
	var skill := TestSupport.make_effect_skill(
		[TestSupport.make_shape_effect()], {"id": "skill:shape", "costs": {"mana": 120.0}}
	)
	assert_bool(SkillLedger.apply_grant(_player.actor_id, skill)).is_true()
	_player.cooldowns.clear()
	assert_bool(TestSupport.pin_failed_red_roll(_arena, _player)).is_true()
	_order = []

	var event := _player.verb_controller.resolve("dodge", {})

	assert_str(event["outcome"]).is_equal("fail")
	assert_bool(event["ctx"]["red"]["success"]).is_false()
	assert_array(event["skills_fired"]).is_empty()
	assert_array(_frames()).is_empty()
	assert_int(_overlay().stored_count()).is_equal(0)


## A free skill is never gated off by the pool (RFC 0015 B1): a body in the red
## alone does not stop it, so its shape is cast on the failed roll.
func test_a_body_in_the_red_does_not_stop_a_free_skill() -> void:
	_prime_and_grant([TestSupport.make_shape_effect()])
	_player.cooldowns.clear()
	assert_bool(TestSupport.pin_failed_red_roll(_arena, _player)).is_true()
	_order = []

	var event := _player.verb_controller.resolve("dodge", {})

	assert_array(event["skills_fired"]).contains_exactly(["skill:shape"])
	assert_array(_frames()).is_not_empty()


func test_a_whiffed_strike_writes_nothing_and_still_reports_zero() -> void:
	_prime_and_grant([TestSupport.make_shape_effect({"verb": "strike"})])
	_enemy.open_iframes()

	var event := _cast("strike", {"target": _enemy})

	assert_str(event["outcome"]).is_equal("fail")
	assert_int(_overlay().stored_count()).is_equal(0)
	var frames := _frames()
	assert_array(frames).has_size(1)
	assert_int(frames[0]["cell_count"]).is_equal(0)


func test_a_hard_refusal_emits_nothing_and_writes_nothing() -> void:
	_prime_and_grant(
		[TestSupport.make_shape_effect(), TestSupport.make_shape_effect({"verb": "strike"})]
	)

	TestSupport.place_at_edge_gap(_enemy, _player, 500.0)
	var out_of_range := _cast("strike", {"target": _enemy})
	_assert_refused(out_of_range, "range")
	TestSupport.place_at_edge_gap(_enemy, _player, GAP_PX)

	_player.mana_component.reset()
	_order = []
	_player.cooldowns["dodge"] = _player.turn_count + 5
	var cooling := _player.verb_controller.resolve("dodge", {})
	_assert_refused(cooling, "cooldown")

	_player.cooldowns.clear()
	_player.stagger(5000)
	_order = []
	var staggered := _player.verb_controller.resolve("dodge", {})
	_assert_refused(staggered, "staggered")


func test_out_of_combat_a_shape_casts_without_a_roll() -> void:
	_prime_and_grant([TestSupport.make_shape_effect()])
	_enemy.global_position = Vector2(5000.0, 0.0)

	var event := _cast("dodge")

	assert_str(event["outcome"]).is_equal("success")
	assert_bool(event["ctx"].has("red")).is_false()
	assert_int(_overlay().stored_count()).is_equal(29)
	assert_float(_player.mana_component.current).is_equal(
		_player.mana_component.mana_params.max_mana
	)


func test_two_shape_skills_on_one_verb_give_two_frames_in_ledger_order() -> void:
	TestSupport.prime_dodge_burst(_player)
	var heat := [TestSupport.make_shape_effect()]
	var chill := [TestSupport.make_shape_effect({"damage_type": "chill"})]
	var other := [TestSupport.make_shape_effect({"verb": "strike", "damage_type": "shock"})]
	assert_bool(TestSupport.grant_to(_player, heat, "skill:a")).is_true()
	assert_bool(TestSupport.grant_to(_player, chill, "skill:b")).is_true()
	assert_bool(TestSupport.grant_to(_player, other, "skill:c")).is_true()

	_cast("dodge")

	var types: Array = []
	for frame: Dictionary in _frames():
		types.append(frame["damage_type"])
	assert_array(types).is_equal(["heat", "chill"])
	assert_that(_overlay().terrain_at(_player.global_position)).is_equal("chill")


func test_a_shape_on_another_verb_is_not_cast() -> void:
	_prime_and_grant([TestSupport.make_shape_effect({"verb": "strike"})])

	var event := _cast("dodge")

	assert_array(event["skills_fired"]).contains_exactly(["skill:shape"])
	assert_array(_frames()).is_empty()
	assert_int(_overlay().stored_count()).is_equal(0)


func test_the_event_precedes_the_frame_and_they_share_a_tick() -> void:
	_prime_and_grant([TestSupport.make_shape_effect()])

	var event := _cast("dodge")

	assert_int(_order.size()).is_equal(2)
	assert_str(_order[0][0]).is_equal("event")
	assert_dict(_order[0][1]).is_equal(event)
	assert_str(_order[1][0]).is_equal("frame")
	assert_int(_order[1][1]["t_ticks"]).is_equal(int(event["t_ticks"]))
	assert_array(event.keys()).is_equal(UNTYPED_KEYS)

	for damage_type: String in ["dark", "light"]:
		SkillLedger.clear()
		_overlay().end_run()
		_prime_and_grant([TestSupport.make_shape_effect({"damage_type": damage_type})])
		_cast("dodge")
		assert_str(_frames()[0]["damage_type"]).is_equal(damage_type)
		assert_that(_overlay().terrain_at(_player.global_position)).is_equal(damage_type)


func test_the_cap_drops_the_outer_ring() -> void:
	_player.attributes = {"dex": 100.0}
	_arena.floor_state.floor_doc = {"resilience": 0}
	_prime_and_grant([TestSupport.make_shape_effect({"radius": 12})])
	var disc := ShapeCast.disc(FloorOverlay.cell_of(_player.global_position), 12)
	var room := FloorOverlay.MAX_CELLS - 100
	assert_int(_overlay().write_cells(_far_cells(room), "chill", 10, -1)).is_equal(room)

	_cast("dodge")

	assert_int(_frames()[0]["cell_count"]).is_equal(100)
	assert_that(_overlay().terrain_at(TestSupport.cell_center(disc[99]))).is_equal("heat")
	assert_that(_overlay().terrain_at(TestSupport.cell_center(disc[100]))).is_null()

	_overlay().end_run()
	var near: Array = disc.slice(0, 5)
	_overlay().write_cells(_far_cells(FloorOverlay.MAX_CELLS - 5) + near, "chill", 10, -1)
	assert_int(_overlay().stored_count()).is_equal(FloorOverlay.MAX_CELLS)

	_cast("dodge")

	assert_int(_frames()[0]["cell_count"]).is_equal(5)
	for cell: Vector2i in near:
		assert_that(_overlay().terrain_at(TestSupport.cell_center(cell))).is_equal("heat")
	assert_that(_overlay().terrain_at(TestSupport.cell_center(disc[5]))).is_null()


func test_the_run_clock_not_the_wall_clock_stamps_expiry() -> void:
	_prime_and_grant([TestSupport.make_shape_effect()])
	_overlay().seed_from_floor(TestSupport.overlay_floor_doc(SHOCK))
	TestSupport.set_tick(_arena, 500)

	var event := _cast("dodge")

	assert_int(event["t_ticks"]).is_equal(500)
	for row: Array in _overlay().snapshot()["cells"]:
		assert_int(row[4]).is_equal(2600)
	TestSupport.set_tick(_arena, 2599)
	assert_that(_overlay().terrain_at(_player.global_position)).is_equal("heat")
	TestSupport.set_tick(_arena, 2600)
	assert_dict(_overlay().cell_at(_player.global_position)).is_equal(SHOCK)


func test_two_identical_casts_leave_identical_snapshots() -> void:
	_prime_and_grant([TestSupport.make_shape_effect()])
	TestSupport.set_tick(_arena, 100)
	_cast("dodge")
	var first := _overlay().snapshot()

	_overlay().end_run()
	TestSupport.set_tick(_arena, 100)
	_cast("dodge")

	assert_array(first["cells"]).is_not_empty()
	assert_dict(_overlay().snapshot()).is_equal(first)


func test_a_bare_fixture_without_an_arena_skips_silently() -> void:
	var bare: PlayerActor = auto_free(TestSupport.make_player("player:bare"))
	add_child(bare)
	TestSupport.prime_dodge_burst(bare)
	assert_bool(TestSupport.grant_to(bare, [TestSupport.make_shape_effect()])).is_true()
	_order = []

	var event := TestSupport.resolve_dodge(bare)
	ShapeCast.after_resolution(
		bare, [TestSupport.make_shape_effect()], {"outcome": "success"}, true
	)

	assert_str(event["outcome"]).is_equal("success")
	assert_array(event["skills_fired"]).contains_exactly(["skill:shape"])
	assert_array(_frames()).is_empty()
	assert_int(_overlay().stored_count()).is_equal(0)


func test_a_cast_never_edits_the_floor_document_or_does_damage() -> void:
	var doc := TestSupport.overlay_floor_doc({"damage_type": "heat", "intensity": 40})
	doc["resilience"] = 30
	_arena.floor_state.floor_doc = doc
	var before := doc.duplicate(true)
	_prime_and_grant([TestSupport.make_shape_effect()])

	_cast("dodge")

	assert_int(_overlay().stored_count()).is_greater(0)
	assert_dict(_arena.floor_state.floor_doc).is_equal(before)
	# The cast itself does no damage. What each body lost is the one hazard tick
	# (RFC 0012 B10) of the beat the dodge spent, on the cell written under it.
	for body: Actor in [_enemy, _player]:
		var at := body.global_position
		assert_that(_overlay().terrain_at(at)).is_equal("heat")
		var tick := HazardTick.damage_for(_overlay().intensity_at(at), body.resist, "heat")
		assert_float(body.hp_max - body.hp).is_equal_approx(tick, 0.000001)


# A source scan standing in for an RPC counter the engine lacks; replace it with a
# real count if one appears.
func test_the_source_names_no_clock_or_random_stream() -> void:
	var text := FileAccess.get_file_as_string(SOURCE)
	assert_str(text).is_not_empty()
	for token: String in ["Time.", "randi", "randf", "RandomNumberGenerator", "rng_for"]:
		assert_bool(text.contains(token)).override_failure_message(token).is_false()


# A source scan standing in for an RPC counter the engine lacks; replace it with a
# real count if one appears.
func test_the_snapshot_is_sent_once_at_the_end_not_per_effect() -> void:
	var text := FileAccess.get_file_as_string(SOURCE)
	assert_int(text.count("sync_to_all_peers")).is_equal(1)
	var start := text.find("static func write(")
	assert_int(start).is_greater(-1)
	var end := text.find("static func", start + 1)
	var body := text.substr(start, end - start if end > start else -1)
	assert_bool(body.contains("sync_to_all_peers")).is_false()


## `TestSupport.prime_dodge_burst`, then `TestSupport.grant_to` of `effects` as
## `skill:shape`, in that order, so no priming dodge fires it.
func _prime_and_grant(effects: Array) -> void:
	TestSupport.prime_dodge_burst(_player)
	assert_bool(TestSupport.grant_to(_player, effects)).is_true()


## `verb` with the cooldowns and the pool cleared, so the gate refuses only what a
## case sets up to refuse. Forgets what the priming emitted.
func _cast(verb: String, aim := {}) -> Dictionary:
	_player.cooldowns.clear()
	_player.mana_component.reset()
	_order = []
	return _player.verb_controller.resolve(verb, aim)


## One dodge on a floor whose document is `doc`, from a clear overlay: what it
## wrote, as `[cell_count, intensity at the caster]`.
func _cast_on(doc: Dictionary) -> Array:
	_arena.floor_state.floor_doc = doc
	_overlay().end_run()
	_cast("dodge")
	var frames := _frames()
	assert_array(frames).has_size(1)
	return [int(frames[0]["cell_count"]), _overlay().intensity_at(_player.global_position)]


func _assert_refused(event: Dictionary, reason: String) -> void:
	assert_str(event["outcome"]).override_failure_message(reason).is_equal("fail")
	assert_array(_frames()).override_failure_message(reason).is_empty()
	assert_int(_overlay().stored_count()).override_failure_message(reason).is_equal(0)


## `count` distinct cells far from the caster, a row at a time.
func _far_cells(count: int) -> Array:
	var cells: Array = []
	for index: int in count:
		cells.append(Vector2i(1000 + index % 64, 1000 + floori(index / 64.0)))
	return cells


func _frames() -> Array:
	var frames: Array = []
	for entry: Array in _order:
		if entry[0] == "frame":
			frames.append(entry[1])
	return frames


func _overlay() -> FloorOverlay:
	return _arena.floor_overlay


## The overlay's snapshot rows without their expiry tick, which moves with the
## run clock between casts.
func _rows() -> Array:
	var rows: Array = []
	for row: Array in _overlay().snapshot()[FloorOverlay.CELLS_KEY]:
		rows.append(row.slice(0, 4))
	return rows


func _on_event(event: Dictionary) -> void:
	_order.append(["event", event])


func _on_frame(payload: Dictionary) -> void:
	_order.append(["frame", payload])


## The skill-authored entries of `actor`: the dodge's heat disc is centred on the
## caster, so the hazard tick (RFC 0014 B2) also leaves a `rider:` entry on it.
func _authored_modifiers(actor: Actor) -> Array:
	return actor.stat_modifiers.filter(
		func(entry: Variant) -> bool:
			return not str((entry as Dictionary)["skill"]).begins_with(BlowRider.RIDER_SKILL_PREFIX)
	)
