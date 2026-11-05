extends GdUnitTestSuite

# The rider on a strike (RFC 0014 B1; the D-RIDERTABLE, D-RIDERSCALE, D-RIDERSTACK
# and D-RIDERREPLAY proposals are not yet in ARCHITECTURE.md). A landed typed
# blow attaches a timed attribute modifier to its target, `rider:<type>`, whose
# size is the blow's final multiplier: block times the opposition gap times
# `1 - resist`. Heat lowers `con` and chill lowers `dex`; shock pushes a hostile's
# `next_at` later by a delay (B3, #948) and attaches no modifier. A player or an
# NPC takes no delay (player delay is a design, tracked in #959). Everything runs
# on the authority inside `VerbController.resolve` (D-AUTH), so the suite drives
# `resolve` directly.
#
# The pure half drives `BlowRider.rider_for`, `BlowRider.attach` and
# `StatModifiers.set_timed` through `contract/fixtures/rider_vectors/`, read from
# the dev tree through `ContractFixtures.rider_vectors`. Godot parses every number
# as a float, so a delta is compared with `is_equal` (every vector is dyadic and
# so exact) and a turn count through `int()`.
#
# The enemy holds no attributes in the strike cases, so the opposition gap is
# exactly 1.0 and a strike's strength is `1 - resist` times the block multiplier.
# The helpers are private on purpose: `test_support.gd` is at its line ceiling.

const GAP_PX := 20.0
const HP := 1000.0
const TYPED_ID := "skill:typed"
const DAMAGE_TYPE := "damage_type"
const ENTRY_KEYS := ["skill", "effect", "target", "delta", "until_turn"]
const EVENT_KEYS := [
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
const SCHEDULE := ["dodge", "dodge", "dodge", "strike"]
const APPROX := 1e-9

var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_player = auto_free(TestSupport.make_player("player:rider"))
	add_child(_player)
	_enemy = auto_free(TestSupport.make_enemy("enemy:rider"))
	add_child(_enemy)
	_player.global_position = Vector2.ZERO
	_player.hp_max = HP
	_player.hp = HP
	_reset_enemy()


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


# --- the vectors, through BlowRider.rider_for ----------------------------------


func test_every_strength_case_matches_rider_for() -> void:
	for case: Dictionary in _vectors()["strength_cases"]:
		var id := str(case["id"])
		var got := BlowRider.rider_for(str(case["type"]), float(case["strength"]))
		var expect: Variant = case["expect"]
		if expect == null:
			assert_dict(got).override_failure_message(id).is_empty()
			continue
		if str(expect["kind"]) == BlowRider.RIDER_KIND_DELAY:
			assert_array(got.keys()).override_failure_message(id).contains_exactly_in_any_order(
				["kind", "ticks"]
			)
			assert_str(str(got["kind"])).override_failure_message(id).is_equal(
				BlowRider.RIDER_KIND_DELAY
			)
			assert_int(int(got["ticks"])).override_failure_message(id).is_equal(
				int(expect["ticks"])
			)
			continue
		assert_array(got.keys()).override_failure_message(id).contains_exactly_in_any_order(
			["kind", "attribute", "delta", "turns"]
		)
		assert_str(str(got["kind"])).override_failure_message(id).is_equal(str(expect["kind"]))
		assert_str(str(got["attribute"])).override_failure_message(id).is_equal(
			str(expect["attribute"])
		)
		assert_float(float(got["delta"])).override_failure_message(id).is_equal(
			float(expect["delta"])
		)
		assert_int(int(got["turns"])).override_failure_message(id).is_equal(int(expect["turns"]))


func test_rider_for_gives_nothing_for_a_type_with_no_row() -> void:
	for damage_type: String in ["dark", "light", "unknown", ""]:
		(
			assert_dict(BlowRider.rider_for(damage_type, 1.0))
			. override_failure_message(damage_type)
			. is_empty()
		)
	assert_dict(BlowRider.rider_for("heat", 0.0)).is_empty()
	assert_dict(BlowRider.rider_for("heat", -1.0)).is_empty()
	assert_dict(BlowRider.rider_for("shock", 0.0)).is_empty()
	assert_dict(BlowRider.rider_for("shock", -1.0)).is_empty()


## The constants are a mirror of the vectors' header, not a second source: a
## retune edits both, and this is where a one-sided retune fails.
func test_the_magnitude_constants_mirror_the_vectors_header() -> void:
	var magnitudes: Dictionary = _vectors()["magnitudes"]
	assert_array(BlowRider.ATTR_MAGNITUDES.keys()).contains_exactly_in_any_order(["heat", "chill"])
	for damage_type: String in BlowRider.ATTR_MAGNITUDES:
		var held: Dictionary = BlowRider.ATTR_MAGNITUDES[damage_type]
		var vector: Dictionary = magnitudes[damage_type]
		assert_float(float(held["base_delta"])).is_equal(float(vector["base_delta"]))
		assert_int(int(held["turns"])).is_equal(int(vector["turns"]))
	assert_int(BlowRider.DELAY_BASE_TICKS).is_equal(int(magnitudes["shock"]["base_delay"]))


## B3: the delay is the header's base times the strength, rounded half away from
## zero, and a delay that rounds to nothing is no rider.
func test_shock_rider_for_is_the_delay_the_header_gives() -> void:
	assert_dict(BlowRider.rider_for("shock", 1.0)).is_equal(
		{"kind": BlowRider.RIDER_KIND_DELAY, "ticks": 350}
	)
	assert_dict(BlowRider.rider_for("shock", 0.75)).is_equal(
		{"kind": BlowRider.RIDER_KIND_DELAY, "ticks": 263}
	)
	assert_dict(BlowRider.rider_for("shock", 0.0009765625)).is_empty()


## R4: the vectors state the unclamped figure, so the saturation pin is here.
func test_the_rider_path_clamps_a_delta_at_the_attribute_floor() -> void:
	assert_float(float(BlowRider.rider_for("heat", 4.0)["delta"])).is_equal(-5.0)
	assert_float(float(BlowRider.rider_for("heat", 2.0)["delta"])).is_equal(-5.0)
	assert_float(float(BlowRider.rider_for("chill", 4.0)["delta"])).is_equal(-5.0)
	assert_float(float(BlowRider.rider_for("heat", 1.5)["delta"])).is_equal(-4.5)
	assert_float(StatModifiers.ATTR_ADD_MIN).is_equal(-5.0)


func test_a_refresh_of_a_saturated_rider_keeps_the_floor() -> void:
	BlowRider.attach(_enemy, "heat", 2.0)
	BlowRider.attach(_enemy, "heat", 4.0)

	assert_array(_enemy.stat_modifiers).has_size(1)
	assert_float(float(_enemy.stat_modifiers[0]["delta"])).is_equal(-5.0)


# --- the vectors, through BlowRider.attach -------------------------------------


func test_every_refresh_case_is_what_attach_leaves() -> void:
	for case: Dictionary in _vectors()["refresh_cases"]:
		var id := str(case["id"])
		var damage_type := str(case["type"])
		var base := _base_delta(damage_type)
		_reset_enemy()
		_enemy.turns_taken = 7
		var existing: Dictionary = case["existing"]
		_enemy.stat_modifiers = [
			_entry(
				damage_type,
				-(base * float(existing["strength"])),
				7 + int(existing["remaining_turns"])
			)
		]

		BlowRider.attach(_enemy, damage_type, float((case["incoming"] as Dictionary)["strength"]))

		var expect: Dictionary = case["expect"]
		assert_array(_enemy.stat_modifiers).override_failure_message(id).has_size(1)
		var entry: Dictionary = _enemy.stat_modifiers[0]
		assert_float(float(entry["delta"])).override_failure_message(id).is_equal(
			-(base * float(expect["strength"]))
		)
		(
			assert_int(int(entry["until_turn"]) - _enemy.turns_taken)
			. override_failure_message(id)
			. is_equal(int(expect["remaining_turns"]))
		)


func test_every_coexist_case_keeps_the_held_order_and_appends_a_new_type() -> void:
	for case: Dictionary in _vectors()["coexist_cases"]:
		var id := str(case["id"])
		_reset_enemy()
		_enemy.turns_taken = 4
		var held: Array = []
		for row: Dictionary in case["held"]:
			var damage_type := str(row["type"])
			held.append(
				_entry(
					damage_type,
					-(_base_delta(damage_type) * float(row["strength"])),
					4 + int(row["remaining_turns"])
				)
			)
		_enemy.stat_modifiers = held
		var incoming: Dictionary = case["incoming"]

		BlowRider.attach(_enemy, str(incoming["type"]), float(incoming["strength"]))

		var expect: Array = case["expect"]
		assert_array(_enemy.stat_modifiers).override_failure_message(id).has_size(expect.size())
		for position: int in expect.size():
			var row: Dictionary = expect[position]
			var entry: Dictionary = _enemy.stat_modifiers[position]
			var label := "%s[%d]" % [id, position]
			assert_str(str(entry["skill"])).override_failure_message(label).is_equal(
				_rider_skill(str(row["type"]))
			)
			(
				assert_float(-float(entry["delta"]) / _base_delta(str(row["type"])))
				. override_failure_message(label)
				. is_equal(float(row["strength"]))
			)
			(
				assert_int(int(entry["until_turn"]) - _enemy.turns_taken)
				. override_failure_message(label)
				. is_equal(int(row["remaining_turns"]))
			)


func test_attach_gives_nothing_for_a_null_body_a_dark_and_a_light() -> void:
	BlowRider.attach(null, "heat", 1.0)
	BlowRider.attach(null, "shock", 1.0)
	for damage_type: String in ["dark", "light", "", "unknown"]:
		BlowRider.attach(_enemy, damage_type, 1.0)
	BlowRider.attach(_enemy, "heat", 0.0)

	assert_array(_enemy.stat_modifiers).is_empty()
	assert_int(_enemy.next_at).is_equal(0)


## B3: a delay pushes from the later of the hostile's `next_at` and now (a bare
## fixture reads now as 0), and each landed blow adds its own: no refresh.
func test_attach_delays_a_hostile_from_the_later_of_next_at_and_now() -> void:
	BlowRider.attach(_enemy, "shock", 1.0)
	assert_int(_enemy.next_at).is_equal(350)

	_enemy.next_at = 100
	BlowRider.attach(_enemy, "shock", 1.0)
	assert_int(_enemy.next_at).is_equal(450)

	_enemy.next_at = 0
	BlowRider.attach(_enemy, "shock", 1.0)
	BlowRider.attach(_enemy, "shock", 1.0)
	assert_int(_enemy.next_at).is_equal(700)
	assert_array(_enemy.stat_modifiers).is_empty()


func test_attach_writes_the_row_s_attribute_for_each_type() -> void:
	BlowRider.attach(_enemy, "heat", 1.0)
	BlowRider.attach(_enemy, "chill", 1.0)

	(
		assert_array(
			_enemy.stat_modifiers.map(func(entry: Dictionary) -> String: return entry["target"])
		)
		. is_equal([_attr_target("con"), _attr_target("dex")])
	)
	assert_float(ActorAttributes.effective(_enemy, "con")).is_equal(47.0)
	assert_float(ActorAttributes.effective(_enemy, "dex")).is_equal(47.0)


# --- StatModifiers.set_timed ---------------------------------------------------


func test_set_timed_on_a_null_body_is_a_no_op() -> void:
	StatModifiers.set_timed(null, _rider_skill("heat"), 0, _attr_target("con"), -1.0, 3)

	assert_array(_enemy.stat_modifiers).is_empty()


func test_set_timed_writes_a_new_entry_with_exactly_the_five_keys() -> void:
	_enemy.turns_taken = 2

	StatModifiers.set_timed(_enemy, _rider_skill("heat"), 0, _attr_target("con"), -2.0, 3)

	assert_array(_enemy.stat_modifiers).has_size(1)
	var entry: Dictionary = _enemy.stat_modifiers[0]
	assert_array(entry.keys()).is_equal(ENTRY_KEYS)
	(
		assert_dict(entry)
		. is_equal(
			{
				"skill": _rider_skill("heat"),
				"effect": 0,
				"target": _attr_target("con"),
				"delta": -2.0,
				"until_turn": 5,
			}
		)
	)


func test_set_timed_on_a_live_entry_keeps_the_larger_and_resets_the_deadline() -> void:
	StatModifiers.set_timed(_enemy, _rider_skill("heat"), 0, _attr_target("con"), -3.0, 3)
	_enemy.turns_taken = 2

	StatModifiers.set_timed(_enemy, _rider_skill("heat"), 0, _attr_target("con"), -1.0, 3)

	assert_array(_enemy.stat_modifiers).has_size(1)
	assert_float(float(_enemy.stat_modifiers[0]["delta"])).is_equal(-3.0)
	assert_int(int(_enemy.stat_modifiers[0]["until_turn"])).is_equal(5)

	StatModifiers.set_timed(_enemy, _rider_skill("heat"), 0, _attr_target("con"), -4.0, 3)

	assert_array(_enemy.stat_modifiers).has_size(1)
	assert_float(float(_enemy.stat_modifiers[0]["delta"])).is_equal(-4.0)
	assert_int(int(_enemy.stat_modifiers[0]["until_turn"])).is_equal(5)


func test_set_timed_replaces_the_list_it_does_not_edit_it() -> void:
	StatModifiers.set_timed(_enemy, _rider_skill("heat"), 0, _attr_target("con"), -3.0, 3)
	var before: Array = _enemy.stat_modifiers
	var snapshot := before.duplicate(true)

	StatModifiers.set_timed(_enemy, _rider_skill("heat"), 0, _attr_target("con"), -4.0, 3)

	assert_bool(is_same(before, _enemy.stat_modifiers)).is_false()
	assert_array(before).is_equal(snapshot)


## The caller clamps; `set_timed` is not `prepare`, which holds the one clamp.
func test_set_timed_stores_the_delta_it_is_handed() -> void:
	StatModifiers.set_timed(_enemy, _rider_skill("heat"), 0, _attr_target("con"), -9.0, 3)

	assert_float(float(_enemy.stat_modifiers[0]["delta"])).is_equal(-9.0)


func test_set_timed_keeps_another_skill_and_another_effect_apart() -> void:
	StatModifiers.set_timed(_enemy, _rider_skill("heat"), 0, _attr_target("con"), -3.0, 3)
	StatModifiers.set_timed(_enemy, _rider_skill("chill"), 0, _attr_target("dex"), -3.0, 3)
	StatModifiers.set_timed(_enemy, _rider_skill("heat"), 1, _attr_target("con"), -1.0, 3)

	assert_array(_enemy.stat_modifiers).has_size(3)


# --- strike-driven: the rider on a real blow -----------------------------------


func test_a_neutral_chill_strike_lowers_dex_and_a_heat_strike_lowers_con() -> void:
	_grant([_strike_effect("chill")])
	_strike()

	assert_float(ActorAttributes.effective(_enemy, "dex")).is_equal(50.0 - 3.0)
	assert_float(ActorAttributes.effective(_enemy, "con")).is_equal(50.0)

	SkillLedger.clear()
	_reset_enemy()
	_grant([_strike_effect("heat")])
	_strike()

	assert_float(ActorAttributes.effective(_enemy, "con")).is_equal(47.0)
	assert_float(ActorAttributes.effective(_enemy, "dex")).is_equal(50.0)
	assert_array(_enemy.stat_modifiers).has_size(1)
	assert_str(str(_enemy.stat_modifiers[0]["skill"])).is_equal(_rider_skill("heat"))


func test_the_rider_strength_is_one_minus_resist_as_the_vectors_say() -> void:
	for pair: Array in [[0.75, "heat_resisted"], [-0.5, "heat_weakness"]]:
		SkillLedger.clear()
		_reset_enemy()
		_grant([_strike_effect("heat")])
		_enemy.resist = {"heat": pair[0]}

		_strike()

		assert_array(_enemy.stat_modifiers).override_failure_message(str(pair[1])).has_size(1)
		(
			assert_float(float(_enemy.stat_modifiers[0]["delta"]))
			. override_failure_message(str(pair[1]))
			. is_equal(_vector_delta(str(pair[1])))
		)


## D-TICKS: three of the target's own turns, and the third takes it away.
func test_the_rider_lasts_three_of_the_targets_own_turns() -> void:
	_grant([_strike_effect("heat")])
	_strike()
	var clock := TimelineClock.new()

	for turn: int in [1, 2]:
		clock.advance(_enemy)
		(
			assert_float(ActorAttributes.effective(_enemy, "con"))
			. override_failure_message("after advance %d of 3" % turn)
			. is_equal(47.0)
		)

	clock.advance(_enemy)

	assert_array(_enemy.stat_modifiers).is_empty()
	assert_float(ActorAttributes.effective(_enemy, "con")).is_equal(50.0)


## R2: a blocked blow debuffs less, at the block column's power, whatever the
## strike's own power was.
func test_a_blocking_target_gets_a_weaker_rider() -> void:
	_grant([_strike_effect("heat")])
	_enemy.blocking = true
	_enemy.block_press_is_fresh = false
	var block_power := _enemy.verb_controller.modified_spec(VerbParams.BLOCK).power

	_strike()

	assert_array(_enemy.stat_modifiers).has_size(1)
	var delta := float(_enemy.stat_modifiers[0]["delta"])
	assert_float(delta).is_equal_approx(-(3.0 * block_power), APPROX)
	assert_float(delta).is_greater(-3.0)


func test_the_rider_does_not_depend_on_the_strikes_power() -> void:
	_grant([_strike_effect("heat", 2.0)])
	_enemy.blocking = true
	_enemy.block_press_is_fresh = false
	var block_power := _enemy.verb_controller.modified_spec(VerbParams.BLOCK).power

	_strike()

	assert_float(float(_enemy.stat_modifiers[0]["delta"])).is_equal_approx(
		-(3.0 * block_power), APPROX
	)


## R2: the opposition gap is in the strength. Both bodies are off neutral, and
## the expected delta is read off `opposition_multiplier` before the strike.
func test_the_opposition_gap_scales_the_rider() -> void:
	_player.attributes = {"str": 70.0}
	_enemy.attributes = {"con": 40.0}
	var gap := StrikeSwing.opposition_multiplier(_player, _enemy)
	assert_float(gap).is_greater(1.0)
	_grant([_strike_effect("heat")])

	_strike()

	assert_float(float(_enemy.stat_modifiers[0]["delta"])).is_equal_approx(
		maxf(-5.0, -(3.0 * gap)), APPROX
	)


func test_the_gap_and_a_weakness_compose_and_saturate_at_the_floor() -> void:
	_player.attributes = {"str": 90.0}
	_enemy.attributes = {"con": 10.0}
	_enemy.resist = {"heat": -0.5}
	var gap := StrikeSwing.opposition_multiplier(_player, _enemy)
	assert_float(3.0 * gap * 1.5).is_greater(5.0)
	_grant([_strike_effect("heat")])

	_strike()

	assert_float(float(_enemy.stat_modifiers[0]["delta"])).is_equal(-5.0)


# --- strike-driven: nothing attaches -------------------------------------------


func test_an_untyped_strike_attaches_nothing() -> void:
	_strike()
	_assert_no_rider()

	SkillLedger.clear()
	_reset_enemy()
	_grant([_strike_effect("")])
	_strike()

	assert_float(_enemy.hp).is_less(HP)
	_assert_no_rider()


func test_dark_and_light_strike_untyped_and_attach_nothing() -> void:
	for damage_type: String in ["dark", "light"]:
		SkillLedger.clear()
		_reset_enemy()
		_grant([_strike_effect(damage_type)])
		_enemy.resist = {damage_type: -0.5}

		_strike()

		assert_float(_enemy.hp).override_failure_message(damage_type).is_less(HP)
		_assert_no_rider(damage_type)


func test_a_dodge_a_parry_and_a_gate_refusal_attach_nothing() -> void:
	for outcome: String in ["dodge", "parry", "gate"]:
		SkillLedger.clear()
		_reset_enemy()
		_grant([_strike_effect("heat")])
		_enemy.resist = {"heat": -0.5}
		match outcome:
			"dodge":
				_enemy.open_iframes()
			"parry":
				_enemy.blocking = true
				_enemy.block_press_is_fresh = true
			"gate":
				TestSupport.place_at_edge_gap(_enemy, _player, 500.0)

		var event := _strike()

		assert_str(str(event["outcome"])).override_failure_message(outcome).is_equal("fail")
		assert_float(_enemy.hp).override_failure_message(outcome).is_equal(HP)
		_assert_no_rider(outcome)


func test_a_jump_and_a_crouch_that_miss_attach_nothing() -> void:
	for pair: Array in [
		[HeightLayer.AIRBORNE, Attack.SHAPE_SWEEP], [HeightLayer.CROUCHED, Attack.SHAPE_SWING]
	]:
		SkillLedger.clear()
		_reset_enemy()
		_grant([_strike_effect("heat")])
		_enemy.height_layer = pair[0]

		var event := _strike({"shape": pair[1]})

		assert_str(str(event["outcome"])).is_equal("fail")
		_assert_no_rider(str(pair[1]))


func test_full_resistance_gives_strength_zero_and_attaches_nothing() -> void:
	_grant([_strike_effect("heat")])
	_enemy.resist = {"heat": 1.0}

	_strike()

	assert_float(_enemy.hp).is_equal(HP)
	_assert_no_rider()


## B3 (#948): shock's rider is a delay. The blow lands, the hostile is pushed
## later on the clock by the base delay, and no timed modifier is written.
func test_a_shock_strike_delays_a_hostile_once_and_adds_no_modifier() -> void:
	_enemy.next_at = 123
	_grant([_strike_effect("shock")])

	var event := _strike()

	assert_str(str(event[DAMAGE_TYPE])).is_equal("shock")
	assert_float(_enemy.hp).is_less(HP)
	assert_int(_enemy.next_at).is_equal(123 + 350)
	assert_array(_enemy.stat_modifiers).is_empty()


## Full resistance makes the strength 0, so `deal` never calls `attach`: the
## seam and the strike agree.
func test_full_resistance_does_not_delay() -> void:
	BlowRider.attach(_enemy, "shock", 0.0)
	assert_int(_enemy.next_at).is_equal(0)

	_grant([_strike_effect("shock")])
	_enemy.resist = {"shock": 1.0}

	_strike()

	assert_float(_enemy.hp).is_equal(HP)
	_assert_no_rider()


## The `hp > 0` guard in `deal`: a blow that empties its target delays nothing.
func test_a_shock_that_kills_delays_nothing() -> void:
	StrikeSwing.deal(_enemy, HP * 2.0, "k", "", "shock", 1.0)

	assert_float(_enemy.hp).is_equal(0.0)
	assert_int(_enemy.next_at).is_equal(0)


## R1: delay is hostiles only. A player's delay is a design, tracked in #959,
## and an NPC's `next_at` has no reader.
func test_a_shock_on_a_player_or_an_npc_attaches_nothing() -> void:
	var npc: NPCSquare = auto_free(TestSupport.make_npc("npc:rider"))
	add_child(npc)
	for body: Actor in [_player, npc]:
		body.next_at = 77

		BlowRider.attach(body, "shock", 4.0)
		StrikeSwing.deal(body, 1.0, "k", "", "shock", 4.0)

		assert_int(body.next_at).override_failure_message(body.actor_id).is_equal(77)
		assert_array(body.stat_modifiers).override_failure_message(body.actor_id).is_empty()


## #744: a type on persuade's power is engine-inert, and will damage is as it was.
func test_a_typed_persuade_attaches_nothing() -> void:
	_grant([_effect("verb.persuade.power", "mul", 1.0, {DAMAGE_TYPE: "heat"})])
	_enemy.resist = {"heat": -0.5}
	_enemy.disposition = 0.0
	var will_before := _enemy.will
	var power := _player.verb_controller.verb_params.get_spec("persuade").power

	TestSupport.prime_dodge_burst(_player)
	_player.cooldowns.clear()
	var event := _player.verb_controller.resolve("persuade", {"target": _enemy})

	assert_array(event["skills_fired"]).contains_exactly([TYPED_ID])
	assert_float(will_before - _enemy.will).is_equal(power)
	_assert_no_rider()


func test_a_blow_that_kills_attaches_nothing() -> void:
	_enemy.hp = 5.0
	_grant([_strike_effect("heat")])

	_strike()

	assert_float(_enemy.hp).is_equal(0.0)
	assert_array(_enemy.stat_modifiers).is_empty()


# --- the deal door -------------------------------------------------------------


func test_deal_without_a_strength_is_the_hazard_path_and_attaches_nothing() -> void:
	var dealt := StrikeSwing.deal(_enemy, 10.0, "hazard:heat", "", "heat")

	assert_float(dealt).is_equal(10.0)
	assert_float(_enemy.hp).is_equal(HP - 10.0)
	assert_array(_enemy.stat_modifiers).is_empty()


func test_deal_with_a_strength_attaches_after_the_damage() -> void:
	StrikeSwing.deal(_enemy, 10.0, "k", "", "heat", 1.0)

	assert_float(_enemy.hp).is_equal(HP - 10.0)
	assert_array(_enemy.stat_modifiers).has_size(1)
	assert_float(float(_enemy.stat_modifiers[0]["delta"])).is_equal(-3.0)


func test_deal_attaches_nothing_for_strength_zero_or_an_untyped_blow() -> void:
	StrikeSwing.deal(_enemy, 10.0, "k", "", "heat", 0.0)
	StrikeSwing.deal(_enemy, 10.0, "k", "", "", 1.0)

	assert_float(_enemy.hp).is_equal(HP - 20.0)
	assert_array(_enemy.stat_modifiers).is_empty()


func test_deal_attaches_nothing_to_a_target_it_empties_or_finds_at_zero() -> void:
	StrikeSwing.deal(_enemy, HP * 2.0, "k", "", "heat", 1.0)

	assert_float(_enemy.hp).is_equal(0.0)
	assert_array(_enemy.stat_modifiers).is_empty()

	StrikeSwing.deal(_enemy, 10.0, "k", "", "heat", 1.0)

	assert_array(_enemy.stat_modifiers).is_empty()


# --- stacking and refresh through real strikes ---------------------------------


## The first heat rider lowers `con`, so the second strike's gap, and its
## strength, is higher: only the entry count and the deadline are asserted.
func test_two_heat_strikes_leave_one_entry_and_reset_the_deadline() -> void:
	_grant([_strike_effect("heat")])
	_strike()
	assert_int(int(_enemy.stat_modifiers[0]["until_turn"])).is_equal(3)
	TimelineClock.new().advance(_enemy)

	_strike()

	assert_array(_enemy.stat_modifiers).has_size(1)
	assert_str(str(_enemy.stat_modifiers[0]["skill"])).is_equal(_rider_skill("heat"))
	assert_int(int(_enemy.stat_modifiers[0]["until_turn"])).is_equal(_enemy.turns_taken + 3)
	assert_int(_enemy.turns_taken).is_equal(1)


func test_heat_then_chill_coexist_and_chill_reads_the_lowered_con() -> void:
	_grant([_strike_effect("heat")])
	_strike()
	SkillLedger.clear()
	_grant([_strike_effect("chill")])
	var gap := StrikeSwing.opposition_multiplier(_player, _enemy)

	_strike()

	assert_array(_enemy.stat_modifiers).has_size(2)
	assert_str(str(_enemy.stat_modifiers[0]["skill"])).is_equal(_rider_skill("heat"))
	assert_str(str(_enemy.stat_modifiers[1]["skill"])).is_equal(_rider_skill("chill"))
	assert_float(float(_enemy.stat_modifiers[1]["delta"])).is_equal_approx(-(3.0 * gap), APPROX)


# --- authority and replay ------------------------------------------------------


## R11: a client's copy only ever receives the list by replication.
func test_a_replica_s_list_is_unchanged_by_an_attach() -> void:
	var side := _replica_side()
	var replica: EnemySquare = auto_free(TestSupport.make_enemy("enemy:replica"))
	(side["root"] as Node).add_child(replica)
	assert_bool(ActorAttributes.is_replica(replica)).is_true()
	var entry := _entry("heat", -1.0, 9)
	replica.stat_modifiers = [entry]

	BlowRider.attach(replica, "heat", 2.0)
	BlowRider.attach(replica, "chill", 1.0)
	StatModifiers.set_timed(replica, _rider_skill("heat"), 0, _attr_target("con"), -4.0, 3)
	StrikeSwing.deal(replica, 1.0, "k", "", "heat", 1.0)

	assert_array(replica.stat_modifiers).is_equal([entry])
	(side["root"] as Node).remove_child(replica)
	_free_replica_side(side)


## R3: `next_at` is authority-owned, so a replica hostile is not delayed either.
func test_a_replica_hostile_is_not_delayed() -> void:
	var side := _replica_side()
	var replica: EnemySquare = auto_free(TestSupport.make_enemy("enemy:replica-delay"))
	(side["root"] as Node).add_child(replica)
	assert_bool(ActorAttributes.is_replica(replica)).is_true()
	replica.next_at = 50

	BlowRider.attach(replica, "shock", 2.0)
	StrikeSwing.deal(replica, 1.0, "k", "", "shock", 1.0)

	assert_int(replica.next_at).is_equal(50)
	(side["root"] as Node).remove_child(replica)
	_free_replica_side(side)


## R11, the typed-strike variant of the stat-modifier replay pin: the rider adds
## no Event key, so a typed run's final Event is the riderless twin's.
func test_a_typed_run_adds_no_event_key_beyond_the_type_and_its_resistance() -> void:
	var landed := _run_schedule("player:rider-a", Vector2(0.0, 1000.0), {}, "heat")
	var twin := _run_schedule("player:rider-b", Vector2(0.0, 3000.0), {"heat": 1.0}, "heat")

	var event: Dictionary = landed["events"][SCHEDULE.size() - 1]
	assert_array(event.keys()).is_equal(EVENT_KEYS + [DAMAGE_TYPE, "resist_applied"])
	assert_array(event.keys()).is_equal((twin["events"][SCHEDULE.size() - 1] as Dictionary).keys())
	assert_array(ContractLoader.validate("event", event)).is_empty()
	assert_array((landed["enemy"] as EnemySquare).stat_modifiers).has_size(1)
	assert_array((twin["enemy"] as EnemySquare).stat_modifiers).is_empty()

	var shock := _run_schedule("player:rider-f", Vector2(0.0, 11000.0), {}, "shock")
	var shock_twin := _run_schedule(
		"player:rider-g", Vector2(0.0, 13000.0), {"shock": 1.0}, "shock"
	)
	var shock_event: Dictionary = shock["events"][SCHEDULE.size() - 1]
	var twin_event: Dictionary = shock_twin["events"][SCHEDULE.size() - 1]
	assert_array(shock_event.keys()).is_equal(EVENT_KEYS + [DAMAGE_TYPE, "resist_applied"])
	assert_array(shock_event.keys()).is_equal(twin_event.keys())
	assert_array(ContractLoader.validate("event", shock_event)).is_empty()
	assert_int((shock["enemy"] as EnemySquare).next_at).is_equal(350)
	assert_int((shock_twin["enemy"] as EnemySquare).next_at).is_equal(0)


func test_the_same_typed_schedule_twice_gives_identical_modifier_lists() -> void:
	var first := _run_schedule("player:rider-c", Vector2(0.0, 5000.0), {}, "heat")
	var second := _run_schedule("player:rider-d", Vector2(0.0, 7000.0), {}, "heat")

	var one: Array = (first["enemy"] as EnemySquare).stat_modifiers
	var two: Array = (second["enemy"] as EnemySquare).stat_modifiers
	assert_array(one).has_size(1)
	assert_array(two).is_equal(one)


func test_an_untyped_run_leaves_the_target_with_no_modifier() -> void:
	var run := _run_schedule("player:rider-e", Vector2(0.0, 9000.0), {}, "")

	var event: Dictionary = run["events"][SCHEDULE.size() - 1]
	assert_array(event.keys()).is_equal(EVENT_KEYS)
	assert_array((run["enemy"] as EnemySquare).stat_modifiers).is_empty()


# --- helpers -------------------------------------------------------------------


func _vectors() -> Dictionary:
	return ContractFixtures.rider_vectors(self)


func _base_delta(damage_type: String) -> float:
	return float((_vectors()["magnitudes"][damage_type] as Dictionary)["base_delta"])


func _vector_delta(id: String) -> float:
	for case: Dictionary in _vectors()["strength_cases"]:
		if str(case["id"]) == id:
			return float((case["expect"] as Dictionary)["delta"])
	fail("no strength case %s" % id)
	return 0.0


func _rider_skill(damage_type: String) -> String:
	return BlowRider.RIDER_SKILL_PREFIX + damage_type


func _attr_target(attribute: String) -> String:
	return StatModifiers.ATTR_PREFIX + attribute


## A rider entry as `StatModifiers.set_timed` writes it, on the attribute the
## table names for `damage_type`.
func _entry(damage_type: String, delta: float, until_turn: int) -> Dictionary:
	var row: Dictionary = ContractLoader.rider_table()[damage_type]
	return {
		"skill": _rider_skill(damage_type),
		"effect": 0,
		"target": _attr_target(str(row["attribute"])),
		"delta": delta,
		"until_turn": until_turn,
	}


func _assert_no_rider(label: String = "") -> void:
	assert_array(_enemy.stat_modifiers).override_failure_message(label).is_empty()
	assert_int(_enemy.next_at).override_failure_message(label).is_equal(0)


## A fresh, unguarded, full-health, attribute-less target in reach, holding
## nothing, with its clock at its start.
func _reset_enemy() -> void:
	_enemy.hp_max = HP
	_enemy.hp = HP
	_enemy.resist = {}
	_enemy.attributes = {}
	_enemy.exhaustion_component.current = 0.0
	_enemy.blocking = false
	_enemy.block_press_is_fresh = false
	_enemy.close_iframes()
	_enemy.height_layer = HeightLayer.GROUND
	_enemy.stat_modifiers = []
	_enemy.next_at = 0
	_enemy.turns_taken = 0
	TestSupport.place_at_edge_gap(_enemy, _player, GAP_PX)


## Primes the trigger, then strikes the enemy with the cooldown and pool cleared
## so the gate refuses only what a case sets up to refuse.
func _strike(aim_extra: Dictionary = {}) -> Dictionary:
	TestSupport.prime_dodge_burst(_player)
	_player.cooldowns.clear()
	_player.mana_component.reset()
	var aim := {"target": _enemy}
	for key in aim_extra:
		aim[key] = aim_extra[key]
	return _player.verb_controller.resolve("strike", aim)


func _grant(effects: Array) -> void:
	assert_bool(TestSupport.grant_to(_player, effects, TYPED_ID)).is_true()


## `verb.strike.power` times `power`, typed `damage_type` unless that is empty.
static func _strike_effect(damage_type: String, power: float = 1.0) -> Dictionary:
	var extra := {DAMAGE_TYPE: damage_type} if damage_type != "" else {}
	return _effect("verb.strike.power", "mul", power, extra)


static func _effect(
	target: String, op: String, value: Variant, extra: Dictionary = {}
) -> Dictionary:
	var effect := {"target": target, "op": op, "value": value, "when": null, "duration": "instant"}
	for key in extra:
		effect[key] = extra[key]
	return effect


## `SCHEDULE` for one fresh player against one fresh enemy holding `resist`,
## with a `damage_type` strike skill granted first ("" for an untyped one).
## Returns the events the player emitted and the enemy.
func _run_schedule(
	actor_id: String, at: Vector2, resist: Dictionary, damage_type: String
) -> Dictionary:
	var player: PlayerActor = auto_free(TestSupport.make_player(actor_id))
	add_child(player)
	player.global_position = at
	var enemy: EnemySquare = auto_free(TestSupport.make_enemy("%s:mark" % actor_id))
	add_child(enemy)
	TestSupport.place_at_edge_gap(enemy, player, GAP_PX)
	enemy.resist = resist
	assert_bool(TestSupport.grant_to(player, [_strike_effect(damage_type)], TYPED_ID)).is_true()

	for verb in SCHEDULE:
		var aim := {"shape": "swing", "target": enemy} if verb == "strike" else {}
		player.verb_controller.request_verb(verb, aim)

	var events: Array = []
	for event: Dictionary in EventSink.events():
		if event["actor"] == actor_id:
			events.append(event)
	return {"events": events, "enemy": enemy}


## `test_stat_modifiers.gd`'s `_replica_side`, copied: a subtree whose
## multiplayer API holds a client peer that never connects, so a body added under
## it is a replica (`ActorAttributes.is_replica`). No shared extraction here.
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
