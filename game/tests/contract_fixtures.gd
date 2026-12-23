class_name ContractFixtures
extends RefCounted

## The golden-fixture I/O the contract suites share: reading one fixture
## document, listing a doc type's `valid` or `invalid` directory, sweeping that
## directory for its verdicts, and judging `link_message` fixtures named one by
## one. Each helper that reads a file takes the calling suite and asserts
## through it. Not a test suite itself; `scripts/game-tests.sh` excludes it.
## Carved out of `test_contract_loader.gd` when that suite split by document
## (#712).
##
## It also holds what the condition suites share (RFC 0012 B7): the condition
## vectors, the split of a vector's flat ctx into the event ctx and the world,
## and the shells that seat a condition in an effect's `when`, an aura's `when`
## or a motif's `where`. `leaf`, `split_ctx` and `motif_with_where` read no file
## and take no suite.
##
## `assert_vectors_dir_holds_only` is the guard a flat vectors directory's suite
## runs on its one file, so the bundled `res://contract` fallback fails in one
## place: the gap-curve, strike-typing, condition-vectors and stat-block suites
## all call it. `strike_typing_vectors` reads the typed-strike vectors
## (RFC 0012 B4), `rider_vectors` the rider vectors (RFC 0014 S1, B1), and
## `pool_on_defeat_vectors` the defeat-share vectors (RFC 0015 A3),
## `armed_cap_vectors` the armed cap vectors (RFC 0016 S1), and
## `skill_xp_vectors`, `held_cap_vectors` and `upgrade_share_vectors` the skill
## XP, held cap and upgrade share vectors (RFC 0017 S2), and `clash_vectors` the
## clash odds and draw order (RFC 0020 S2).
##
## `link_message_fixture` reads one link frame by name, `grant_motif_fixture`
## the one frame of the flat `grant_motif` directory (#781), and
## `skills_duplicate_id_fixture` the one of the flat `skills_duplicate_id`
## directory (#784), and `grant_retires_self_fixture` the one of the flat
## `grant_retires_self` directory (RFC 0015 S4); all read through `flat_frame_fixture`.

const EFFECT := "effect/valid/02_simple_mul_conditional.json"
const AURA := "effect/valid/06_aura.json"
## Read from the dev tree, as `test_gap_curve.gd` reads its vectors:
## `scripts/sync-game-contract.sh` does not bundle the directory.
const CONDITION_VECTORS_DIR := "%s/fixtures/condition_vectors"
const CONDITION_VECTORS_FILE := "01_vectors.json"
const STRIKE_TYPING_VECTORS_DIR := "%s/fixtures/strike_typing"
const STRIKE_TYPING_VECTORS_FILE := "01_vectors.json"
const RIDER_VECTORS_DIR := "%s/fixtures/rider_vectors"
const RIDER_VECTORS_FILE := "01_vectors.json"
const GAP_CURVE_VECTORS_DIR := "%s/fixtures/gap_curve"
const GAP_CURVE_VECTORS_FILE := "01_vectors.json"
const POOL_ON_DEFEAT_VECTORS_DIR := "%s/fixtures/pool_on_defeat"
const POOL_ON_DEFEAT_VECTORS_FILE := "01_vectors.json"
const ARMED_CAP_VECTORS_DIR := "%s/fixtures/armed_cap"
const ARMED_CAP_VECTORS_FILE := "01_vectors.json"
const SKILL_XP_VECTORS_DIR := "%s/fixtures/skill_xp"
const SKILL_XP_VECTORS_FILE := "01_vectors.json"
const HELD_CAP_VECTORS_DIR := "%s/fixtures/held_cap"
const HELD_CAP_VECTORS_FILE := "01_vectors.json"
const UPGRADE_SHARE_VECTORS_DIR := "%s/fixtures/upgrade_share"
const UPGRADE_SHARE_VECTORS_FILE := "01_vectors.json"
const CLASH_VECTORS_DIR := "%s/fixtures/clash_vectors"
const CLASH_VECTORS_FILE := "01_vectors.json"
## The grant whose `motif.id` is not its `skill.trigger` (#781): a flat directory
## because JSON Schema cannot compare two fields, so no matrix judges it. Read
## from the dev tree; the bundled mirror has no such directory.
const GRANT_MOTIF_DIR := "%s/fixtures/grant_motif"
const GRANT_MOTIF_ID_MISMATCH_FILE := "01_id_mismatch.json"
## The refresh whose `skills` names one id twice (#784): flat for the same reason,
## since JSON Schema cannot compare items by a key.
const SKILLS_DUPLICATE_ID_DIR := "%s/fixtures/skills_duplicate_id"
const SKILLS_DUPLICATE_ID_FILE := "01_duplicate_id.json"
## The grant whose `retires` names its own `skill.id` (RFC 0015 S4): flat for
## `grant_motif`'s reason, since JSON Schema cannot compare two fields.
const GRANT_RETIRES_SELF_DIR := "%s/fixtures/grant_retires_self"
const GRANT_RETIRES_SELF_FILE := "01_names_the_child.json"


static func load_doc(suite: GdUnitTestSuite, path: String) -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	suite.assert_bool(file != null).override_failure_message("cannot read %s" % path).is_true()
	if file == null:
		return {}
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	(
		suite
		. assert_bool(parsed is Dictionary)
		. override_failure_message("%s is not an object" % path)
		. is_true()
	)
	if not parsed is Dictionary:
		return {}
	return parsed


## The path of the one golden fixture `file_name` of `doc_type`; `kind` is `valid`
## or `invalid`.
static func fixture_path(doc_type: String, kind: String, file_name: String) -> String:
	return "%s/fixtures/%s/%s/%s" % [ContractLoader.contract_dir(), doc_type, kind, file_name]


## Asserts one invalid fixture is refused with exactly `expected`, in order, where
## `assert_named_fixtures` asks only that it is refused at all.
static func assert_refused(
	suite: GdUnitTestSuite, doc_type: String, file_name: String, expected: Array
) -> void:
	var doc := load_doc(suite, fixture_path(doc_type, "invalid", file_name))
	var errors: Array = ContractLoader.validate(doc_type, doc)
	(
		suite
		. assert_array(errors)
		. override_failure_message("%s: got %s" % [file_name, errors])
		. is_equal(expected)
	)


## The valid floor fixture `file_name` with one top-level key set to `value`.
static func floor_with(
	suite: GdUnitTestSuite, key: String, value: Variant, file_name: String = "04_no_boss.json"
) -> Dictionary:
	var floor_doc := load_doc(suite, fixture_path("floor", "valid", file_name))
	floor_doc[key] = value
	return floor_doc


## Asserts a flat vectors directory under the dev tree holds exactly
## `file_name`: a missing or stray file fails here rather than shrinking the
## suite, and a fallback to the bundled `res://contract`, which has no such
## directory, fails loudly. `dir_format` takes the contract dir through `%s`, as
## `"%s/fixtures/gap_curve"` does; `hint` says how to regenerate the file.
static func assert_vectors_dir_holds_only(
	suite: GdUnitTestSuite, dir_format: String, file_name: String, hint: String
) -> void:
	var dir_path := dir_format % ContractLoader.contract_dir()
	var dir := DirAccess.open(dir_path)
	(
		suite
		. assert_object(dir)
		. override_failure_message("no vectors directory at %s; %s" % [dir_path, hint])
		. is_not_null()
	)
	if dir == null:
		return
	var names: Array = Array(dir.get_files())
	suite.assert_array(names).is_equal([file_name])


static func fixture_paths(suite: GdUnitTestSuite, doc_type: String, kind: String) -> Array:
	var dir_path := "%s/fixtures/%s/%s" % [ContractLoader.contract_dir(), doc_type, kind]
	var dir := DirAccess.open(dir_path)
	(
		suite
		. assert_bool(dir != null)
		. override_failure_message("no fixture dir at %s" % dir_path)
		. is_true()
	)
	if dir == null:
		return []
	var paths: Array = []
	for file_name in dir.get_files():
		if file_name.ends_with(".json"):
			paths.append("%s/%s" % [dir_path, file_name])
	paths.sort()
	return paths


static func assert_fixture_verdicts(suite: GdUnitTestSuite, doc_type: String) -> void:
	var valid_paths := fixture_paths(suite, doc_type, "valid")
	suite.assert_int(valid_paths.size()).is_greater(0)
	for path in valid_paths:
		var errors: Array = ContractLoader.validate(doc_type, load_doc(suite, path))
		(
			suite
			. assert_array(errors)
			. override_failure_message(
				"%s should be accepted, got %s" % [path.get_file(), str(errors)]
			)
			. is_empty()
		)

	var invalid_paths := fixture_paths(suite, doc_type, "invalid")
	suite.assert_int(invalid_paths.size()).is_greater(0)
	for path in invalid_paths:
		var errors: Array = ContractLoader.validate(doc_type, load_doc(suite, path))
		(
			suite
			. assert_array(errors)
			. override_failure_message("%s should be rejected, got no errors" % path.get_file())
			. is_not_empty()
		)


## Judges fixtures named one by one, where `assert_fixture_verdicts` globs a
## whole directory. `doc_type` defaults to `link_message`, so the link_message
## suites keep their calls unchanged; the `event` document is the second doc type
## that names fixtures one by one (the RFC 0015 body-pool cases), and it earns
## the parameter.
static func assert_named_fixtures(
	suite: GdUnitTestSuite,
	kind: String,
	file_names: Array,
	expect_valid: bool,
	doc_type: String = ContractLoader.LINK_MESSAGE_DOC_TYPE
) -> void:
	for file_name in file_names:
		var path := (
			"%s/fixtures/%s/%s/%s" % [ContractLoader.contract_dir(), doc_type, kind, file_name]
		)

		var errors: Array = ContractLoader.validate(doc_type, load_doc(suite, path))

		if expect_valid:
			(
				suite
				. assert_array(errors)
				. override_failure_message(
					"%s should be accepted, got %s" % [file_name, str(errors)]
				)
				. is_empty()
			)
		else:
			(
				suite
				. assert_array(errors)
				. override_failure_message("%s should be rejected, got no errors" % file_name)
				. is_not_empty()
			)


## One golden `link_message` fixture by `kind` (`valid` or `invalid`) and file
## name, annotations stripped, so a suite can hand it to `OracleLink.receive_frame`
## as the wire frame it stands for or edit one key of it first.
static func link_message_fixture(
	suite: GdUnitTestSuite, kind: String, file_name: String
) -> Dictionary:
	var path := (
		"%s/fixtures/%s/%s/%s"
		% [ContractLoader.contract_dir(), ContractLoader.LINK_MESSAGE_DOC_TYPE, kind, file_name]
	)
	var doc: Variant = ContractLoader.strip_underscore_keys(load_doc(suite, path))
	return doc if doc is Dictionary else {}


## One whole link frame of a flat fixture directory beside the document types,
## `dir_format` holding one `%s` for the contract root, annotations stripped as
## `link_message_fixture` strips them.
static func flat_frame_fixture(
	suite: GdUnitTestSuite, dir_format: String, file_name: String
) -> Dictionary:
	var path := "%s/%s" % [dir_format % ContractLoader.contract_dir(), file_name]
	var doc: Variant = ContractLoader.strip_underscore_keys(load_doc(suite, path))
	return doc if doc is Dictionary else {}


## One whole `grant` frame of the flat `grant_motif` directory (#781).
static func grant_motif_fixture(suite: GdUnitTestSuite, file_name: String) -> Dictionary:
	return flat_frame_fixture(suite, GRANT_MOTIF_DIR, file_name)


## One whole `refresh` frame of the flat `skills_duplicate_id` directory (#784).
static func skills_duplicate_id_fixture(suite: GdUnitTestSuite, file_name: String) -> Dictionary:
	return flat_frame_fixture(suite, SKILLS_DUPLICATE_ID_DIR, file_name)


## One whole `grant` frame of the flat `grant_retires_self` directory (RFC 0015 S4).
static func grant_retires_self_fixture(suite: GdUnitTestSuite, file_name: String) -> Dictionary:
	return flat_frame_fixture(suite, GRANT_RETIRES_SELF_DIR, file_name)


## The condition vectors document (`contract/README.md`, "Condition vectors").
## Annotations (`_reason`) are stripped through `ContractLoader.strip_underscore_keys`,
## the one strip the game has, as the oracle's helper does and as the README says
## ("stripped by the loaders"); a caller reads the rows off `["cases"]`.
static func condition_vectors(suite: GdUnitTestSuite) -> Dictionary:
	var doc: Variant = ContractLoader.strip_underscore_keys(
		load_doc(
			suite,
			(
				"%s/%s"
				% [CONDITION_VECTORS_DIR % ContractLoader.contract_dir(), CONDITION_VECTORS_FILE]
			)
		)
	)
	return doc if doc is Dictionary else {}


## The typed-strike vectors document (`contract/README.md`, "Typed strikes and
## resistance"), annotations stripped as `condition_vectors` strips them; a
## caller reads `["disabled"]`, `["type_cases"]` and `["multiplier_cases"]`.
static func strike_typing_vectors(suite: GdUnitTestSuite) -> Dictionary:
	var doc: Variant = ContractLoader.strip_underscore_keys(
		load_doc(
			suite,
			(
				"%s/%s"
				% [
					STRIKE_TYPING_VECTORS_DIR % ContractLoader.contract_dir(),
					STRIKE_TYPING_VECTORS_FILE
				]
			)
		)
	)
	return doc if doc is Dictionary else {}


## The rider vectors document (`contract/README.md`, "The rider table and its
## vectors", RFC 0014 S1), annotations stripped as `condition_vectors` strips
## them; a caller reads `["magnitudes"]`, `["strength_cases"]`,
## `["refresh_cases"]` and `["coexist_cases"]`.
static func rider_vectors(suite: GdUnitTestSuite) -> Dictionary:
	var doc: Variant = ContractLoader.strip_underscore_keys(
		load_doc(
			suite, "%s/%s" % [RIDER_VECTORS_DIR % ContractLoader.contract_dir(), RIDER_VECTORS_FILE]
		)
	)
	return doc if doc is Dictionary else {}


## The gap curve vectors document (`contract/README.md`, "The gap curve vectors"),
## annotations stripped as `condition_vectors` strips them; a caller reads
## `["vectors"]`, `["tolerance"]` and `["scale"]`.
static func gap_curve_vectors(suite: GdUnitTestSuite) -> Dictionary:
	var doc: Variant = ContractLoader.strip_underscore_keys(
		load_doc(
			suite,
			(
				"%s/%s"
				% [GAP_CURVE_VECTORS_DIR % ContractLoader.contract_dir(), GAP_CURVE_VECTORS_FILE]
			)
		)
	)
	return doc if doc is Dictionary else {}


## The armed cap vectors (RFC 0016 S1, proposal D-ARMCAP), read the way
## `gap_curve_vectors` reads its file; a caller reads `["vectors"]`, `["base"]` and
## `["step"]`.
static func armed_cap_vectors(suite: GdUnitTestSuite) -> Dictionary:
	var doc: Variant = ContractLoader.strip_underscore_keys(
		load_doc(
			suite,
			(
				"%s/%s"
				% [ARMED_CAP_VECTORS_DIR % ContractLoader.contract_dir(), ARMED_CAP_VECTORS_FILE]
			)
		)
	)
	return doc if doc is Dictionary else {}


## The skill XP vectors (RFC 0017 S2, proposal D-SKILLXP), read the way
## `armed_cap_vectors` reads its file; a caller reads `["vectors"]`,
## `["hash_vectors"]` and the declared constants.
static func skill_xp_vectors(suite: GdUnitTestSuite) -> Dictionary:
	var doc: Variant = ContractLoader.strip_underscore_keys(
		load_doc(
			suite,
			"%s/%s" % [SKILL_XP_VECTORS_DIR % ContractLoader.contract_dir(), SKILL_XP_VECTORS_FILE]
		)
	)
	return doc if doc is Dictionary else {}


## The held cap vectors (RFC 0017 S2, proposal D-HELDCAP), read the way
## `armed_cap_vectors` reads its file; a caller reads `["vectors"]`, `["base"]`,
## `["flat_floors"]` and `["step_floors"]`.
static func held_cap_vectors(suite: GdUnitTestSuite) -> Dictionary:
	var doc: Variant = ContractLoader.strip_underscore_keys(
		load_doc(
			suite,
			"%s/%s" % [HELD_CAP_VECTORS_DIR % ContractLoader.contract_dir(), HELD_CAP_VECTORS_FILE]
		)
	)
	return doc if doc is Dictionary else {}


## The upgrade share vectors (RFC 0017 S2, proposal D-HELDCAP), read the way
## `armed_cap_vectors` reads its file; a caller reads `["vectors"]`, `["tolerance"]`
## and `["decimals"]`.
static func upgrade_share_vectors(suite: GdUnitTestSuite) -> Dictionary:
	var doc: Variant = ContractLoader.strip_underscore_keys(
		load_doc(
			suite,
			(
				"%s/%s"
				% [
					UPGRADE_SHARE_VECTORS_DIR % ContractLoader.contract_dir(),
					UPGRADE_SHARE_VECTORS_FILE
				]
			)
		)
	)
	return doc if doc is Dictionary else {}


## The defeat-share parity vectors (RFC 0015 A3), read the way `gap_curve_vectors`
## reads its file; a caller reads `["vectors"]`, `["non_boss"]`, `["boss"]` and
## `["boss_floor_interval"]`.
static func pool_on_defeat_vectors(suite: GdUnitTestSuite) -> Dictionary:
	var doc: Variant = ContractLoader.strip_underscore_keys(
		load_doc(
			suite,
			(
				"%s/%s"
				% [
					POOL_ON_DEFEAT_VECTORS_DIR % ContractLoader.contract_dir(),
					POOL_ON_DEFEAT_VECTORS_FILE
				]
			)
		)
	)
	return doc if doc is Dictionary else {}


## The clash vectors (RFC 0020 S2, proposal D-ODDS), read the way
## `gap_curve_vectors` reads its file; a caller reads `["chance_cases"]`,
## `["pick_cases"]`, `["order"]`, `["factor"]`, `["ceiling"]` and `["tolerance"]`.
static func clash_vectors(suite: GdUnitTestSuite) -> Dictionary:
	var doc: Variant = ContractLoader.strip_underscore_keys(
		load_doc(
			suite, "%s/%s" % [CLASH_VECTORS_DIR % ContractLoader.contract_dir(), CLASH_VECTORS_FILE]
		)
	)
	return doc if doc is Dictionary else {}


## A vector's flat ctx as the game evaluates it: a world field goes to `world`
## and everything else, `red` and `social_break` included, rides with the event
## ctx, as it does in a recorded event.
static func split_ctx(flat: Dictionary) -> Dictionary:
	var world_fields := ContractConditionChecks.world_fields()
	var event := {}
	var world := {}
	for key: String in flat:
		if key in world_fields:
			world[key] = flat[key]
		else:
			event[key] = flat[key]
	return {"event": event, "world": world}


static func leaf(field: Variant, op: String, value: Variant) -> Dictionary:
	return {"field": field, "op": op, "value": value}


static func effect_with_when(suite: GdUnitTestSuite, when: Variant) -> Dictionary:
	var effect := load_doc(suite, "%s/fixtures/%s" % [ContractLoader.contract_dir(), EFFECT])
	effect["when"] = when
	return effect


static func aura_with_when(suite: GdUnitTestSuite, when: Variant) -> Dictionary:
	var aura := load_doc(suite, "%s/fixtures/%s" % [ContractLoader.contract_dir(), AURA])
	aura["when"] = when
	return aura


static func motif_with_where(where: Variant) -> Dictionary:
	return TestSupport.make_motif(
		{"id": "test_where", "kind": "context", "pattern": {"verb": "dodge", "where": where}}
	)
