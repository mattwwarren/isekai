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
## `FloorLoader.configure` into `build`'s fourth argument, default off. Off, the
## generator is byte-identical to main, which the captured digests pin. Applying
## a block a document carries is never gated (`test_hostile_stat_block.gd`).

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
const MAIN_DIGESTS := {
	3: "563bffee1a6b6134534376b789e653458ef13f8d80a6727f289bd3f25f47222e",
	5: "5765d8c758118d708deea046126346fccd6e5458b5d960035bea5c08c1ae7223",
	7: "d574136559198587361bb289555ebbda4176ae8d405fcb21219878b0a90777bb",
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


## R3: off by default, and off is main, byte for byte: digest identity on floors
## 3, 5, 7 and 10, and no block key on floors 0 to 10.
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
			assert_bool(_has_any_block(doc)).override_failure_message("floor %d" % floor).is_false()


## D-FLOOR: the block draws from its own stream, so the gate-on floor stripped of
## its blocks is main's floor exactly.
func test_a_gate_on_floor_stripped_of_its_blocks_digests_to_main() -> void:
	for floor: int in MAIN_DIGESTS:
		var doc := LocalFloorGenerator.build(DIGEST_WORLD, floor, DIGEST_SEED, true)
		assert_bool(_has_any_block(doc)).is_true()
		var stripped := _digest(_stripped(doc))
		(
			assert_str(stripped)
			. override_failure_message("floor %d stripped digested to %s" % [floor, stripped])
			. is_equal(MAIN_DIGESTS[floor])
		)


## #1217: three on every fodder floor. #1039: past them the headcount is
## `1 + max(0, floor - 1) / 5`, the step on 6, 11, 16, ...
## Floors chosen to be neither boss floors (10, 20, 30) nor multiples of five, so
## the assertion holds whether or not #1043 has emptied the miniboss room.
func test_the_hostile_headcount_steps_after_every_fifth_floor() -> void:
	var expected := {0: 3, 4: 3, 6: 2, 9: 2, 11: 3, 16: 4}
	for floor: int in expected:
		var hostiles := _hostile_spawns(LocalFloorGenerator.build(DIGEST_WORLD, floor, DIGEST_SEED))
		(
			assert_int(hostiles.size())
			. override_failure_message("floor %d has no hostile spawn" % floor)
			. is_greater(0)
		)
		for spawn: Dictionary in hostiles:
			(
				assert_int(int(spawn["count"]))
				. override_failure_message("floor %d hostile count" % floor)
				. is_equal(expected[floor])
			)


## #1039: the 5-to-6 step, on chambers that are not the miniboss event's room. The
## room set may be empty, and the test never assumes the miniboss room holds a hostile.
func test_the_step_lands_on_six_outside_the_miniboss_room() -> void:
	var seen_floor_five := 0
	for seed_value: int in [DIGEST_SEED, 6]:
		var floor_five := LocalFloorGenerator.build(DIGEST_WORLD, 5, seed_value)
		var miniboss_rooms := _miniboss_rooms(floor_five)
		for spawn: Dictionary in _hostile_spawns(floor_five):
			if miniboss_rooms.has(String(spawn["room"])):
				continue
			seen_floor_five += 1
			(
				assert_int(int(spawn["count"]))
				. override_failure_message("floor 5 seed %d room %s" % [seed_value, spawn["room"]])
				. is_equal(1)
			)
		for spawn: Dictionary in _hostile_spawns(
			LocalFloorGenerator.build(DIGEST_WORLD, 6, seed_value)
		):
			(
				assert_int(int(spawn["count"]))
				. override_failure_message("floor 6 seed %d" % seed_value)
				. is_equal(2)
			)
	(
		assert_int(seen_floor_five)
		. override_failure_message("no non-miniboss hostile on floor 5")
		. is_greater(0)
	)


func _hostile_spawns(doc: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for spawn: Dictionary in doc["spawns"]:
		if String(spawn.get("actor_kind", "")) == FloorSpawner.HOSTILE_ACTOR_KIND:
			out.append(spawn)
	return out


func _miniboss_rooms(doc: Dictionary) -> Array[String]:
	var rooms: Array[String] = []
	for event: Dictionary in doc["events"]:
		if String(event["kind"]) == ContractVocabulary.MINIBOSS_EVENT_KIND:
			rooms.append(String(event["room"]))
	return rooms


# --- Derivation, flag on ---------------------------------------------------


func test_every_gate_on_hostile_block_lies_inside_the_files_envelope() -> void:
	var tables := _tables()
	for seed: int in SEEDS:
		for floor: int in LOCAL_FLOOR_MAX + 1:
			var doc := LocalFloorGenerator.build(DIGEST_WORLD, floor, seed, true)
			var hostiles := 0
			for spawn: Dictionary in doc["spawns"]:
				if String(spawn["actor_kind"]) != FloorSpawner.HOSTILE_ACTOR_KIND:
					continue
				hostiles += 1
				_assert_block(tables, spawn, floor, false, "seed %d floor %d" % [seed, floor])
			# A boss floor holds no hostile pack (D-CADENCE as amended by #1043).
			if LocalFloorGenerator.is_boss_floor(floor):
				assert_int(hostiles).override_failure_message("floor %d" % floor).is_equal(0)
			else:
				assert_int(hostiles).override_failure_message("floor %d" % floor).is_greater(0)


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
	assert_bool(_has_any_block(loaded[0])).is_false()
	assert_bool(_hostiles_all_carry_blocks(loaded[1])).is_true()
	var boss_floor: Dictionary = loaded[2]
	assert_bool(_carries_a_block(boss_floor["boss"])).is_true()
	for index: int in FloorLoader.LOCAL_FLOOR_COUNT:
		(
			assert_bool(_has_any_block(loaded[3 + index]))
			. override_failure_message("bundled floor %d" % index)
			. is_false()
		)
	assert_bool(_has_any_block(loaded[-1])).override_failure_message("sticky flag").is_false()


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


func test_a_booted_game_without_the_switch_leaves_every_hostile_store_empty() -> void:
	_bootstrap = TestSupport.boot_game(self, _net.server_root, 0, _boot_args(false))

	var hostiles := _room_hostiles(_bootstrap.arena)
	assert_array(hostiles).is_not_empty()
	for hostile: Actor in hostiles:
		assert_dict(hostile.attributes).override_failure_message(hostile.actor_id).is_empty()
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


func _has_any_block(doc: Dictionary) -> bool:
	var bodies: Array = []
	bodies.append_array(doc["spawns"])
	bodies.append_array(doc["personas"])
	if doc.has("boss"):
		bodies.append(doc["boss"])
	for body: Dictionary in bodies:
		if _carries_a_block(body):
			return true
	return false


func _hostiles_all_carry_blocks(doc: Dictionary) -> bool:
	var hostiles := 0
	for spawn: Dictionary in doc["spawns"]:
		if String(spawn["actor_kind"]) != FloorSpawner.HOSTILE_ACTOR_KIND:
			continue
		hostiles += 1
		if not spawn.has(ActorAttributes.ATTRIBUTES_KEY):
			return false
	return hostiles > 0


func _stripped(doc: Dictionary) -> Dictionary:
	var copy := doc.duplicate(true)
	# RFC 0015 A3: the golden digests predate `pool_on_defeat`; it is asserted separately.
	copy.erase(ContractFloorChecks.POOL_ON_DEFEAT_FIELD)
	var bodies: Array = []
	bodies.append_array(copy["spawns"])
	bodies.append_array(copy["personas"])
	if copy.has("boss"):
		bodies.append(copy["boss"])
	for body: Dictionary in bodies:
		for key: String in BLOCK_AND_BLOW_KEYS:
			body.erase(key)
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
