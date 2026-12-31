extends GdUnitTestSuite

## The offline mirror of RFC 0012 A2's stat blocks (B3): `LocalFloorGenerator`
## re-types the oracle's attribute tables and curve constants, held to the shared
## parity file `contract/fixtures/stat_block/01_tables.json` (the oracle asserts
## the same file in `test_stat_block_parity.py`). The draws are not bit-portable
## between Python and Godot, so blocks are judged against the envelope the file
## describes, never against the oracle's values.
##
## Derivation is gated like the producer's `ISEKAI_SPAWN_ATTRIBUTES`: the
## `--spawn-attributes` switch, parsed as `spawn_attributes`, carried by
## `FloorLoader.configure` into `build`'s fourth argument, default off. Every
## hostile is ranked and carries the `attributes` its points bought either way
## (RFC 0021 B3, `test_local_encounters.gd`); the switch governs the derived block
## those are bought onto, `resist`, `blow_type` and the boss's block. The captured
## digests pin everything on a floor but its encounters. Applying a block a document
## carries is never gated (`test_hostile_stat_block.gd`).

const DIGEST_WORLD := "world-1"
const DIGEST_SEED := 4242

## `LocalFloorGenerator.build` on main, before B3, digested as
## `JSON.stringify(doc, "", true).sha256_text()`. Floors 3 and 7 were captured
## by running this suite against the untouched generator at main `c3add11b`;
## never hand-typed. Floor 10 was re-captured under #1043, because a boss floor
## holds no hostile pack (D-CADENCE as amended): it equals the digest of the
## pre-#1043 floor-10 document with its hostile spawns erased, so nothing else
## moved.
##
## Re-captured under #1176 (shop, firepit and social rooms retired): floors 3 and
## 10 lost their non-miniboss events, and floor 7 lost its social event and the
## firepit guide that event placed. A structural diff of each floor's document
## against the pre-change capture shows only those keys moved; the hostile spawns
## are byte-equal.
##
## Re-captured under #1217 (three 10 HP hostiles a fodder room): only floor 3
## moved, and putting its hostiles' `count` back to 1 and `hp_max` to 30
## reproduces the digest it had. Floor 5 was added then, captured from the
## generator before the change, to hold the first floor past the fodder band.
##
## Re-captured under #1289 (ranked encounters): floors 3, 5 and 7 digest the document
## without `spawns` and `point_total`, taken from the generator before the change, so
## rooms, edges, events and the rest did not move. Floor 10 is a boss floor, has
## neither encounter nor points, and keeps the digest it had.
const MAIN_DIGESTS := {
	3: "7001c00dd5a8a041c4579385e741ac1f617122e9d1e794065bb8f2b47048075f",
	5: "1df6750d5237d90a0975862e5c2afa8c64a550aaf409eb2963aede579319e045",
	7: "eb654a7ff118b134346e29eca7677df5fa27a0743397297eccdd90c93000d06d",
	10: "4bd0b562c3d576fd09fdf053a3b3bd2ba62c4c89d710df1486b1d88e879554e2",
}

const TABLES_DIR := "%s/fixtures/stat_block"
const TABLES_FILE := "01_tables.json"
const RETUNE := (
	"RETUNE: edit contract/fixtures/stat_block/01_tables.json and "
	+ "game/floors/local_floor_generator.gd in the same change"
)
## Every key a hostile or boss body may carry for B3 and B5: the stat block, and
## RFC 0014's `blow_type`, which `STAT_BLOCK_KEYS` deliberately does not hold.
const BLOCK_AND_BLOW_KEYS := (
	ContractFloorChecks.STAT_BLOCK_KEYS + [ContractFloorChecks.BLOW_TYPE_KEY]
)
## What a hostile holds that the switch may not move.
const SWITCH_FREE_KEYS := [
	"room",
	"encounter",
	"archetype",
	"rank",
	"spends",
	"name",
	"hp_max",
	"count",
	"speed",
	"strike_power",
	"telegraph_tier",
]
const SEEDS := [4242, 7, 991]
const EVENT_SEEDS := [4242, 7, 991, 1, 2, 3, 4, 5, 6, 8, 9, 10]
const LOCAL_FLOOR_MAX := 10
const HOSTILE_ROOM_PREFIX := "enemy:room:"

var _net: NetLoopback
var _bootstrap: GameBootstrap


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	# Freed before `_net.teardown()`, for the reason `test_game_bootstrap_listen.gd`
	# gives: the booted game spawned a replicated body.
	_free_bootstrap()
	_net.teardown()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


# --- Parity with the shared file -------------------------------------------


## A missing or stray file fails here rather than shrinking the suite.
func test_the_directory_holds_exactly_the_one_file() -> void:
	ContractFixtures.assert_vectors_dir_holds_only(self, TABLES_DIR, TABLES_FILE, RETUNE)


func test_the_constants_equal_the_files() -> void:
	var tables := _tables()
	_assert_number(tables, "base", LocalFloorGenerator.ATTRIBUTE_BASE)
	_assert_number(tables, "per_floor", LocalFloorGenerator.ATTRIBUTE_PER_FLOOR)
	_assert_number(tables, "fodder_floor_max", LocalFloorGenerator.FODDER_FLOOR_MAX)
	_assert_number(tables, "boss_lift", LocalFloorGenerator.BOSS_ATTRIBUTE_LIFT)
	_assert_number(tables, "jitter", LocalFloorGenerator.ATTRIBUTE_JITTER)
	_assert_number(tables, "scale_min", ContractFloorChecks.ATTRIBUTE_MIN)
	_assert_number(tables, "scale_max", ContractFloorChecks.ATTRIBUTE_MAX)


## R11: the mirror reads the contract's own key list and scale rather than a
## fourth copy, and every copy agrees with the file's order.
func test_the_attribute_order_is_the_files_everywhere() -> void:
	var order: Array = _tables()["attribute_order"]
	assert_array(ActorAttributes.ATTRIBUTE_KEYS).is_equal(order)
	assert_array(ContractFloorChecks.ATTRIBUTE_KEYS).is_equal(order)


func test_the_bias_table_equals_the_files() -> void:
	var tables := _tables()
	var expected: Dictionary = tables["bias_by_archetype"]
	var mirror := LocalFloorGenerator.ATTRIBUTE_BIAS_BY_ARCHETYPE
	assert_array(_sorted_keys(mirror)).override_failure_message(RETUNE).is_equal(
		_sorted_keys(expected)
	)
	var bias_max := int(tables["bias_max"])
	for archetype: String in expected:
		var file_bias: Dictionary = expected[archetype]
		var mirror_bias: Dictionary = mirror.get(archetype, {})
		assert_array(_sorted_keys(mirror_bias)).is_equal(_sorted_keys(file_bias))
		for key: String in file_bias:
			(
				assert_int(int(mirror_bias.get(key, 0)))
				. override_failure_message("%s %s bias; %s" % [archetype, key, RETUNE])
				. is_equal(int(file_bias[key]))
			)
			assert_int(absi(int(mirror_bias.get(key, 0)))).is_less_equal(bias_max)


func test_the_resist_table_equals_the_files() -> void:
	var expected: Dictionary = _tables()["resist_by_archetype"]
	var mirror := LocalFloorGenerator.RESIST_BY_ARCHETYPE
	assert_array(_sorted_keys(mirror)).override_failure_message(RETUNE).is_equal(
		_sorted_keys(expected)
	)
	for archetype: String in expected:
		var file_resist: Dictionary = expected[archetype]
		var mirror_resist: Dictionary = mirror.get(archetype, {})
		assert_array(_sorted_keys(mirror_resist)).is_equal(_sorted_keys(file_resist))
		for damage_type: String in file_resist:
			(
				assert_float(float(mirror_resist.get(damage_type, 0.0)))
				. override_failure_message("%s %s resist; %s" % [archetype, damage_type, RETUNE])
				. is_equal(float(file_resist[damage_type]))
			)


## RFC 0014 B5: the archetype to blow type table. Heat, chill and shock only,
## each a damage type, each an archetype the generator can roll.
func test_the_blow_type_table_equals_the_files() -> void:
	var expected: Dictionary = _tables()["blow_type_by_archetype"]
	var mirror := LocalFloorGenerator.BLOW_TYPE_BY_ARCHETYPE
	assert_array(_sorted_keys(mirror)).override_failure_message(RETUNE).is_equal(
		_sorted_keys(expected)
	)
	for archetype: String in expected:
		(
			assert_str(String(mirror.get(archetype, "")))
			. override_failure_message("%s blow type; %s" % [archetype, RETUNE])
			. is_equal(String(expected[archetype]))
		)
		assert_array(LocalFloorGenerator.HOSTILE_ARCHETYPES).contains([archetype])
		assert_array(ContractLoader.damage_types()).contains([String(expected[archetype])])


func test_the_base_rows_equal_the_files() -> void:
	var rows: Array = _tables()["base_by_floor"]
	assert_array(rows).is_not_empty()
	for row: Dictionary in rows:
		var floor := int(row["floor"])
		(
			assert_int(LocalFloorGenerator.attribute_base(floor))
			. override_failure_message("floor %d hostile base; %s" % [floor, RETUNE])
			. is_equal(int(row["hostile_base"]))
		)
		(
			assert_int(LocalFloorGenerator.boss_attribute_base(floor))
			. override_failure_message("floor %d boss base; %s" % [floor, RETUNE])
			. is_equal(int(row["boss_base"]))
		)


# --- The gate --------------------------------------------------------------


## R3: off by default, and off is main but for its encounters: digest identity on
## floors 3, 5, 7 and 10, and nothing derived on floors 0 to 10.
func test_the_default_build_digests_to_main() -> void:
	for floor: int in MAIN_DIGESTS:
		var omitted := _digest(
			_stripped(LocalFloorGenerator.build(DIGEST_WORLD, floor, DIGEST_SEED))
		)
		var off := _digest(
			_stripped(LocalFloorGenerator.build(DIGEST_WORLD, floor, DIGEST_SEED, false))
		)
		(
			assert_str(omitted)
			. override_failure_message("floor %d digested to %s" % [floor, omitted])
			. is_equal(MAIN_DIGESTS[floor])
		)
		assert_str(off).override_failure_message("floor %d, flag false" % floor).is_equal(
			MAIN_DIGESTS[floor]
		)
	for floor: int in LOCAL_FLOOR_MAX + 1:
		for doc: Dictionary in [
			LocalFloorGenerator.build(DIGEST_WORLD, floor, DIGEST_SEED),
			LocalFloorGenerator.build(DIGEST_WORLD, floor, DIGEST_SEED, false),
		]:
			(
				assert_bool(_has_any_derived(doc))
				. override_failure_message("floor %d" % floor)
				. is_false()
			)


## D-FLOOR: the switch draws only from streams of its own, so nothing on a gate-on
## floor but the blocks differs from main.
func test_a_gate_on_floor_stripped_of_its_blocks_digests_to_main() -> void:
	for floor: int in MAIN_DIGESTS:
		var doc := LocalFloorGenerator.build(DIGEST_WORLD, floor, DIGEST_SEED, true)
		assert_bool(_has_any_derived(doc)).is_true()
		var stripped := _digest(_stripped(doc))
		(
			assert_str(stripped)
			. override_failure_message("floor %d stripped digested to %s" % [floor, stripped])
			. is_equal(MAIN_DIGESTS[floor])
		)


## The switch changes what a body is, never which bodies there are.
func test_the_switch_moves_no_room_rank_spend_hp_or_count() -> void:
	for seed: int in SEEDS:
		for floor: int in LOCAL_FLOOR_MAX + 1:
			var off := LocalFloorGenerator.build(DIGEST_WORLD, floor, seed)
			var on := LocalFloorGenerator.build(DIGEST_WORLD, floor, seed, true)
			(
				assert_str(JSON.stringify(on["spawns"].map(_shape_of)))
				. override_failure_message("seed %d floor %d" % [seed, floor])
				. is_equal(JSON.stringify(off["spawns"].map(_shape_of)))
			)
			assert_int(on.get(ContractFloorChecks.POINT_TOTAL_FIELD, -1)).is_equal(
				off.get(ContractFloorChecks.POINT_TOTAL_FIELD, -1)
			)


func _shape_of(spawn: Dictionary) -> Array:
	return SWITCH_FREE_KEYS.map(func(key: String) -> Variant: return spawn.get(key))


# --- Derivation, flag on ---------------------------------------------------


## The raw block, before any spend: `might` and `guard` leave the envelope by design.
func test_every_gate_on_hostile_block_lies_inside_the_files_envelope() -> void:
	var tables := _tables()
	for seed: int in SEEDS:
		for floor: int in LOCAL_FLOOR_MAX + 1:
			var where := "seed %d floor %d" % [seed, floor]
			var doc := LocalFloorGenerator.build(DIGEST_WORLD, floor, seed, true)
			var encounters := _encounters(doc)
			var ordinals := FloorFixtures.member_ordinals(doc)
			for encounter: String in encounters:
				for member: int in encounters[encounter].size():
					var spawn: Dictionary = encounters[encounter][member]
					var raw := _raw_block(seed, floor, spawn, ordinals[encounter][member])
					raw["archetype"] = spawn["archetype"]
					if spawn.has(ContractFloorChecks.BLOW_TYPE_KEY):
						raw[ContractFloorChecks.BLOW_TYPE_KEY] = spawn[
							ContractFloorChecks.BLOW_TYPE_KEY
						]
					_assert_block(tables, raw, floor, false, where)
			# A boss floor holds no hostile (D-CADENCE as amended by #1043).
			assert_bool(encounters.is_empty()).override_failure_message(where).is_equal(
				LocalFloorGenerator.is_boss_floor(floor)
			)


## Every gate-on body is its own drawn block with its spends bought onto it once. The
## chip encounter's `str` is the next test's.
func test_every_gate_on_hostile_is_its_block_with_its_spends() -> void:
	for seed: int in SEEDS:
		for floor: int in LOCAL_FLOOR_MAX + 1:
			var doc := LocalFloorGenerator.build(DIGEST_WORLD, floor, seed, true)
			var encounters := _encounters(doc)
			var ordinals := FloorFixtures.member_ordinals(doc)
			for encounter: String in encounters:
				for member: int in encounters[encounter].size():
					var spawn: Dictionary = encounters[encounter][member]
					var raw := _raw_block(seed, floor, spawn, ordinals[encounter][member])
					var build := _bought(raw, floor, spawn)
					var attributes: Dictionary = spawn["attributes"].duplicate()
					if encounter == "encounter:%d:0" % floor:
						attributes["str"] = build["attributes"]["str"]
					var where := "seed %d floor %d %s:%d" % [seed, floor, encounter, member]
					assert_dict(attributes).override_failure_message(where).is_equal(
						build["attributes"]
					)
					assert_float(spawn["speed"]).is_equal(build["speed"])
					assert_int(spawn["strike_power"]).is_equal(build["strike_power"])
					assert_dict(spawn.get("resist", {})).override_failure_message(where).is_equal(
						raw.get("resist", {})
					)


## The chip encounter's one raise: on its first body alone, upward, and by the least
## that reaches `Clash.CHIP_PRESSURE`.
func test_the_chip_raise_is_the_least_and_on_the_first_body_alone() -> void:
	var raised := 0
	for seed: int in range(1, 61):
		for floor: int in [3, 5, 9]:
			var where := "seed %d floor %d" % [seed, floor]
			var doc := LocalFloorGenerator.build(DIGEST_WORLD, floor, seed, true)
			var reserved := "encounter:%d:0" % floor
			var chip: Array = _encounters(doc)[reserved]
			var ordinals: Array = FloorFixtures.member_ordinals(doc)[reserved]
			for member: int in chip.size():
				var spawn: Dictionary = chip[member]
				var build := _bought(_raw_block(seed, floor, spawn, ordinals[member]), floor, spawn)
				var lift: int = spawn["attributes"]["str"] - build["attributes"]["str"]
				if member > 0:
					assert_int(lift).override_failure_message(where).is_equal(0)
					continue
				assert_int(lift).override_failure_message(where).is_greater_equal(0)
				if lift == 0:
					continue
				raised += 1
				spawn["attributes"]["str"] -= 1
				(
					assert_float(LocalEncounters.pressure(chip))
					. override_failure_message(where)
					. is_less(Clash.CHIP_PRESSURE)
				)
				spawn["attributes"]["str"] += 1
	assert_int(raised).override_failure_message("no chip group was raised").is_greater(0)


## Encounter id to its bodies, in member order.
func _encounters(doc: Dictionary) -> Dictionary:
	var encounters := {}
	for spawn: Dictionary in FloorFixtures.hostile_spawns(doc):
		(encounters.get_or_add(spawn["encounter"], []) as Array).append(spawn)
	return encounters


func _raw_block(seed: int, floor: int, spawn: Dictionary, member: int) -> Dictionary:
	return LocalFloorGenerator.spawn_stat_block(
		seed,
		floor,
		LocalFloorGenerator.HOSTILE_ATTRIBUTE_KIND,
		"%s:%d" % [spawn["encounter"], member],
		spawn["archetype"]
	)


func _bought(raw: Dictionary, floor: int, spawn: Dictionary) -> Dictionary:
	return LocalEncounters.resolve_build(floor, spawn["rank"], raw["attributes"], spawn["spends"])


func test_the_boss_block_rides_the_boss_curve() -> void:
	var tables := _tables()
	for seed: int in SEEDS:
		for floor: int in [10, 20]:
			var doc := LocalFloorGenerator.build(DIGEST_WORLD, floor, seed, true)
			assert_bool(doc.has("boss")).is_true()
			_assert_block(tables, doc["boss"], floor, true, "boss seed %d floor %d" % [seed, floor])
			# RFC 0014 B5: the boss shares `spawn_stat_block` and must stay untyped.
			(
				assert_bool((doc["boss"] as Dictionary).has(ContractFloorChecks.BLOW_TYPE_KEY))
				. override_failure_message("boss seed %d floor %d" % [seed, floor])
				. is_false()
			)


func test_every_spawn_is_hostile_and_miniboss_events_carry_no_block() -> void:
	var minibosses := 0
	# More seeds than elsewhere: floor 5 has one event slot, and a miniboss is one
	# of its four draws (shop, firepit and social are still drawn but no longer
	# emitted, #1176), so most seeds show none.
	for seed: int in EVENT_SEEDS:
		for floor: int in LOCAL_FLOOR_MAX + 1:
			var doc := LocalFloorGenerator.build(DIGEST_WORLD, floor, seed, true)
			for spawn: Dictionary in doc["spawns"]:
				assert_str(String(spawn["actor_kind"])).is_equal(FloorSpawner.HOSTILE_ACTOR_KIND)
			for event: Dictionary in doc["events"]:
				if String(event["kind"]) == ContractVocabulary.MINIBOSS_EVENT_KIND:
					minibosses += 1
				assert_bool(_carries_a_block(event)).is_false()
			assert_array(doc["personas"]).is_empty()
	assert_int(minibosses).override_failure_message("no miniboss was sampled").is_greater(0)


func test_a_gate_on_floor_is_deterministic_and_seeded() -> void:
	for floor: int in [3, 6, 10]:
		var first := LocalFloorGenerator.build(DIGEST_WORLD, floor, DIGEST_SEED, true)
		var again := LocalFloorGenerator.build(DIGEST_WORLD, floor, DIGEST_SEED, true)
		assert_str(_digest(again)).is_equal(_digest(first))
	var blocks := {}
	for seed: int in SEEDS:
		var block := LocalFloorGenerator.spawn_stat_block(
			seed, 6, LocalFloorGenerator.HOSTILE_ATTRIBUTE_KIND, "room:3", "husk"
		)
		blocks[JSON.stringify(block, "", true)] = true
	(
		assert_int(blocks.size())
		. override_failure_message("three seeds drew one block: %s" % [blocks.keys()])
		. is_greater(1)
	)


func test_a_gate_on_floor_is_contract_valid() -> void:
	for floor: int in range(FloorLoader.LOCAL_FLOOR_COUNT, LOCAL_FLOOR_MAX + 1):
		var doc := LocalFloorGenerator.build(DIGEST_WORLD, floor, DIGEST_SEED, true)
		var errors := ContractLoader.validate("floor", doc)
		assert_array(errors).override_failure_message("floor %d: %s" % [floor, errors]).is_empty()


# --- The launch switch -----------------------------------------------------


func test_the_parser_leaves_the_switch_off_by_default() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray([]))

	assert_bool(parsed[GameBootstrap.SPAWN_ATTRIBUTES_KEY]).is_false()


func test_the_parser_reads_the_switch_and_nothing_else() -> void:
	for extra: Array in [[], ["--server"]]:
		var args := PackedStringArray(extra)
		var plain := GameBootstrap.parse_launch_mode(args)
		args.append("--spawn-attributes")
		var parsed := GameBootstrap.parse_launch_mode(args)

		assert_bool(parsed[GameBootstrap.SPAWN_ATTRIBUTES_KEY]).is_true()
		parsed[GameBootstrap.SPAWN_ATTRIBUTES_KEY] = false
		assert_dict(parsed).is_equal(plain)


func test_other_switches_and_a_valued_form_leave_it_off() -> void:
	for arg: String in ["--skip-intro", "--spawn-attributes=1"]:
		var parsed := GameBootstrap.parse_launch_mode(PackedStringArray([arg]))
		(
			assert_bool(parsed[GameBootstrap.SPAWN_ATTRIBUTES_KEY])
			. override_failure_message(arg)
			. is_false()
		)


# --- The loader chain ------------------------------------------------------


func test_the_loader_derives_only_when_configured_to() -> void:
	var loaded: Array = []
	var loader: FloorLoader = auto_free(FloorLoader.new())
	add_child(loader)
	loader.floor_loaded.connect(func(doc: Dictionary) -> void: loaded.append(doc))

	loader.configure("", GameBootstrap.DEFAULT_WORLD_ID, "", DIGEST_SEED)
	loader.load_floor(5)
	loader.configure("", GameBootstrap.DEFAULT_WORLD_ID, "", DIGEST_SEED, true)
	loader.load_floor(5)
	loader.load_floor(10)
	for floor: int in FloorLoader.LOCAL_FLOOR_COUNT:
		loader.load_floor(floor)
	loader.configure("", GameBootstrap.DEFAULT_WORLD_ID, "", DIGEST_SEED)
	loader.load_floor(5)

	assert_int(loaded.size()).is_equal(4 + FloorLoader.LOCAL_FLOOR_COUNT)
	assert_bool(_has_any_derived(loaded[0])).is_false()
	assert_str(_digest(loaded[1])).is_not_equal(_digest(loaded[0]))
	var boss_floor: Dictionary = loaded[2]
	assert_bool(_carries_a_block(boss_floor["boss"])).is_true()
	for index: int in FloorLoader.LOCAL_FLOOR_COUNT:
		(
			assert_bool(_has_any_derived(loaded[3 + index]))
			. override_failure_message("bundled floor %d" % index)
			. is_false()
		)
		assert_bool(_hostiles_all_carry_attributes(loaded[3 + index])).is_true()
	assert_str(_digest(loaded[-1])).override_failure_message("sticky flag").is_equal(
		_digest(loaded[0])
	)


# --- A booted game ---------------------------------------------------------


func test_a_booted_game_with_the_switch_fills_every_hostile_store() -> void:
	_bootstrap = TestSupport.boot_game(self, _net.server_root, 0, _boot_args(true))

	var hostiles := _room_hostiles(_bootstrap.arena)
	assert_array(hostiles).is_not_empty()
	for hostile: Actor in hostiles:
		(
			assert_array(_sorted_keys(hostile.attributes))
			. override_failure_message(hostile.actor_id)
			. is_equal(_sorted_keys(_six_of(0.0)))
		)


## Off, a body still has the neutral block its points were bought onto, and nothing
## derived beside it.
func test_a_booted_game_without_the_switch_derives_no_resist_or_blow_type() -> void:
	_bootstrap = TestSupport.boot_game(self, _net.server_root, 0, _boot_args(false))

	var hostiles := _room_hostiles(_bootstrap.arena)
	assert_array(hostiles).is_not_empty()
	for hostile: Actor in hostiles:
		(
			assert_float(ActorAttributes.value(hostile.attributes, "dex"))
			. override_failure_message(hostile.actor_id)
			. is_equal(ActorAttributes.NEUTRAL)
		)
		assert_dict(hostile.resist).override_failure_message(hostile.actor_id).is_empty()
		(
			assert_str((hostile as EnemySquare).blow_type)
			. override_failure_message(hostile.actor_id)
			. is_empty()
		)


## RFC 0014 B5: the booted game types exactly the hostiles whose archetype the
## file tables, and no other. Floor 5 may roll no tabled archetype, so the
## coverage is proven by a floor sweep over the generator as well.
func test_a_booted_game_with_the_switch_types_exactly_the_tabled_hostiles() -> void:
	var table: Dictionary = _tables()["blow_type_by_archetype"]
	var typed_in_sweep := 0
	for seed: int in SEEDS:
		for floor: int in LOCAL_FLOOR_MAX + 1:
			var doc := LocalFloorGenerator.build(DIGEST_WORLD, floor, seed, true)
			for spawn: Dictionary in doc["spawns"]:
				if String(spawn["actor_kind"]) == FloorSpawner.HOSTILE_ACTOR_KIND:
					typed_in_sweep += int(spawn.has(ContractFloorChecks.BLOW_TYPE_KEY))
	(
		assert_int(typed_in_sweep)
		. override_failure_message("no tabled archetype was rolled")
		. is_greater(0)
	)

	_bootstrap = TestSupport.boot_game(self, _net.server_root, 0, _boot_args(true))

	var hostiles := _room_hostiles(_bootstrap.arena)
	assert_array(hostiles).is_not_empty()
	for hostile: Actor in hostiles:
		var square := hostile as EnemySquare
		(
			assert_str(square.blow_type)
			. override_failure_message("%s %s" % [square.actor_id, square.archetype])
			. is_equal(String(table.get(square.archetype, "")))
		)


# --- Helpers ---------------------------------------------------------------


func _tables() -> Dictionary:
	var path := "%s/%s" % [TABLES_DIR % ContractLoader.contract_dir(), TABLES_FILE]
	var parsed: Variant = ContractLoader.read_json(path)
	assert_bool(parsed is Dictionary).override_failure_message("unreadable %s" % path).is_true()
	return parsed if parsed is Dictionary else {}


func _assert_number(tables: Dictionary, key: String, mirror: float) -> void:
	(
		assert_float(float(tables.get(key, -1.0)))
		. override_failure_message("%s drifted from the file; %s" % [key, RETUNE])
		. is_equal(mirror)
	)


## Each attribute an integer inside `clamp(base + bias +- jitter)` computed from
## the FILE, and `resist` the file's table or absent, never `{}`.
func _assert_block(
	tables: Dictionary, carrier: Dictionary, floor: int, boss: bool, where: String
) -> void:
	var archetype := String(carrier["archetype"])
	(
		assert_bool(carrier.has(ActorAttributes.ATTRIBUTES_KEY))
		. override_failure_message(where)
		. is_true()
	)
	if not carrier.has(ActorAttributes.ATTRIBUTES_KEY):
		return
	var block: Dictionary = carrier[ActorAttributes.ATTRIBUTES_KEY]
	var order: Array = tables["attribute_order"]
	assert_array(block.keys()).override_failure_message(where).is_equal(order)
	var base := (
		int(tables["base"])
		+ int(tables["per_floor"]) * maxi(0, floor - int(tables["fodder_floor_max"]))
	)
	if boss:
		base += int(tables["boss_lift"])
	var bias: Dictionary = (tables["bias_by_archetype"] as Dictionary).get(archetype, {})
	var jitter := int(tables["jitter"])
	var low_bound := int(tables["scale_min"])
	var high_bound := int(tables["scale_max"])
	for key: String in order:
		var value: Variant = block[key]
		assert_int(typeof(value)).override_failure_message("%s %s" % [where, key]).is_equal(
			TYPE_INT
		)
		var centre := base + int(bias.get(key, 0))
		var low := clampi(centre - jitter, low_bound, high_bound)
		var high := clampi(centre + jitter, low_bound, high_bound)
		(
			assert_int(int(value))
			. override_failure_message(
				(
					"%s %s %s=%s not in [%d, %d]; %s"
					% [where, archetype, key, value, low, high, RETUNE]
				)
			)
			. is_between(low, high)
		)
	_assert_blow_type(tables, carrier, archetype, boss, where)
	var table: Variant = (tables["resist_by_archetype"] as Dictionary).get(archetype)
	if table == null:
		(
			assert_bool(carrier.has(ActorAttributes.RESIST_KEY))
			. override_failure_message(where)
			. is_false()
		)
		return
	assert_bool(carrier.has(ActorAttributes.RESIST_KEY)).override_failure_message(where).is_true()
	var resist: Dictionary = carrier.get(ActorAttributes.RESIST_KEY, {})
	assert_array(_sorted_keys(resist)).is_equal(_sorted_keys(table))
	for damage_type: String in table:
		assert_float(float(resist.get(damage_type, 9.0))).is_equal(float(table[damage_type]))


## A hostile carries `blow_type` exactly when its archetype is in the file's
## table, and then the file's value; a boss never does. Done before the resist
## branch returns early, so a resist-less archetype is still checked.
func _assert_blow_type(
	tables: Dictionary, carrier: Dictionary, archetype: String, boss: bool, where: String
) -> void:
	var key := ContractFloorChecks.BLOW_TYPE_KEY
	var table: Dictionary = tables["blow_type_by_archetype"]
	if boss or not table.has(archetype):
		(
			assert_bool(carrier.has(key))
			. override_failure_message("%s %s" % [where, archetype])
			. is_false()
		)
		return
	assert_bool(carrier.has(key)).override_failure_message("%s %s" % [where, archetype]).is_true()
	(
		assert_str(String(carrier.get(key, "")))
		. override_failure_message("%s %s; %s" % [where, archetype, RETUNE])
		. is_equal(String(table[archetype]))
	)


func _carries_a_block(body: Dictionary) -> bool:
	for key: String in BLOCK_AND_BLOW_KEYS:
		if body.has(key):
			return true
	return false


## True when `doc` holds anything only the switch derives: a `resist` or `blow_type`
## anywhere, or `attributes` on a body that is no ranked hostile.
func _has_any_derived(doc: Dictionary) -> bool:
	var bodies: Array = doc["personas"].duplicate()
	if doc.has("boss"):
		bodies.append(doc["boss"])
	for spawn: Dictionary in doc["spawns"]:
		var body := spawn.duplicate()
		if spawn["actor_kind"] == FloorSpawner.HOSTILE_ACTOR_KIND:
			body.erase(ActorAttributes.ATTRIBUTES_KEY)
		bodies.append(body)
	return bodies.any(_carries_a_block)


func _hostiles_all_carry_attributes(doc: Dictionary) -> bool:
	var hostiles := FloorFixtures.hostile_spawns(doc)
	return (
		not hostiles.is_empty()
		and hostiles.all(
			func(spawn: Dictionary) -> bool: return spawn.has(ActorAttributes.ATTRIBUTES_KEY)
		)
	)


func _stripped(doc: Dictionary) -> Dictionary:
	var copy := doc.duplicate(true)
	# RFC 0015 A3: the golden digests predate `pool_on_defeat`; it is asserted separately.
	copy.erase(ContractFloorChecks.POOL_ON_DEFEAT_FIELD)
	# #1289: a floor with a pool digests without what the pool bought.
	if copy.has(ContractFloorChecks.POINT_TOTAL_FIELD):
		copy.erase(ContractFloorChecks.POINT_TOTAL_FIELD)
		copy.erase("spawns")
	if copy.has("boss"):
		for key: String in BLOCK_AND_BLOW_KEYS:
			copy["boss"].erase(key)
	return copy


func _boot_args(spawn_attributes: bool) -> PackedStringArray:
	var args := PackedStringArray(["--skip-intro", "--floor=5", "--seed=%d" % DIGEST_SEED])
	if spawn_attributes:
		args.append("--spawn-attributes")
	return args


func _room_hostiles(arena: Arena) -> Array:
	var hostiles: Array = []
	for child: Node in arena.actors.get_children():
		if child is Actor and (child as Actor).actor_id.begins_with(HOSTILE_ROOM_PREFIX):
			hostiles.append(child)
	return hostiles


func _six_of(value: float) -> Dictionary:
	var store := {}
	for key: String in ActorAttributes.ATTRIBUTE_KEYS:
		store[key] = value
	return store


func _free_bootstrap() -> void:
	if is_instance_valid(_bootstrap):
		_bootstrap.free()
	_bootstrap = null


static func _sorted_keys(dict: Dictionary) -> Array:
	var keys := dict.keys()
	keys.sort()
	return keys


static func _digest(doc: Dictionary) -> String:
	return JSON.stringify(doc, "", true).sha256_text()
