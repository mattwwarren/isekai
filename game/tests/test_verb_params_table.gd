extends GdUnitTestSuite

# Every tunable number in B1 lives in a Resource, never as a literal in verb or
# movement code. This suite is the table's fixture: if a number moves, it moves
# here first.

const DEFAULT_VERB_PARAMS := "res://resources/defaults/verb_params.tres"

# verb -> [cost, range, cooldown_turns, power]. An unused column is 0. The
# cooldowns are the shipped milliseconds at 700 ms to the turn, rounded up
# (D-COOLDOWN).
const EXPECTED := {
	"dodge": [22.0, 140.0, 1, 0.0],
	"strike": [15.0, 64.0, 1, 12.0],
	"block": [6.0, 0.0, 0, 0.7],
	"parry": [10.0, 0.0, 1, 0.0],
	"sprint": [4.0, 0.0, 0, 0.0],
	"jump": [12.0, 90.0, 1, 0.0],
	"crouch": [0.0, 0.0, 0, 0.0],
	"sneak": [0.0, 0.0, 0, 0.0],
	"observe": [3.0, 260.0, 2, 0.0],
	"persuade": [18.0, 200.0, 2, 10.0],
	"intimidate": [20.0, 220.0, 2, 14.0],
	"deceive": [16.0, 200.0, 3, 12.0],
	"soothe": [14.0, 180.0, 3, 8.0],
}


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_default_resource_loads() -> void:
	var params: VerbParams = load(DEFAULT_VERB_PARAMS)
	(
		assert_object(params)
		. override_failure_message("cannot load %s" % DEFAULT_VERB_PARAMS)
		. is_not_null()
	)


func test_every_verb_matches_the_table() -> void:
	var params: VerbParams = load(DEFAULT_VERB_PARAMS)
	for verb in EXPECTED:
		var spec: VerbSpec = params.get_spec(verb)
		assert_object(spec).override_failure_message("%s has no spec" % verb).is_not_null()
		if spec == null:
			continue
		var row: Array = EXPECTED[verb]
		var actual := [spec.cost, spec.range, spec.cooldown_turns, spec.power]
		(
			assert_array(actual)
			. override_failure_message("%s: expected %s, got %s" % [verb, str(row), str(actual)])
			. is_equal(row)
		)


func test_the_table_covers_exactly_the_contract_verbs() -> void:
	var params: VerbParams = load(DEFAULT_VERB_PARAMS)
	(
		assert_array(params.verbs())
		. override_failure_message(
			"VerbParams must stay in sync with the contract verb enum (D-VERBS)"
		)
		. contains_exactly_in_any_order(ContractLoader.verbs())
	)


## The typed-out list is the assertion with teeth: `verbs()` is rebuilt from the
## constants, so comparing the constants to it would pass with a typo in one.
func test_verb_constants_match_the_contract_verbs() -> void:
	var typed: Array = [
		VerbParams.DODGE,
		VerbParams.STRIKE,
		VerbParams.BLOCK,
		VerbParams.PARRY,
		VerbParams.SPRINT,
		VerbParams.JUMP,
		VerbParams.CROUCH,
		VerbParams.SNEAK,
		VerbParams.OBSERVE,
		VerbParams.PERSUADE,
		VerbParams.INTIMIDATE,
		VerbParams.DECEIVE,
		VerbParams.SOOTHE,
	]
	(
		assert_array(typed)
		. override_failure_message("a VerbParams id constant drifted from the contract (D-VERBS)")
		. contains_exactly_in_any_order(ContractLoader.verbs())
	)
	assert_array(EXPECTED.keys()).contains_exactly_in_any_order(typed)


## `verbs()` hands out a fresh array: `backlash_remap` and `debug_loadout` may
## mutate what they get, and that must not reach the shared constant.
func test_verb_ids_is_the_same_thirteen_in_the_same_order_as_verbs() -> void:
	var params: VerbParams = load(DEFAULT_VERB_PARAMS)
	var fresh := params.verbs()
	assert_array(fresh).is_equal(VerbParams.VERB_IDS)
	fresh.clear()
	assert_int(VerbParams.VERB_IDS.size()).is_equal(13)
	assert_int(params.verbs().size()).is_equal(13)


func test_the_expected_table_itself_covers_the_contract_verbs() -> void:
	assert_array(EXPECTED.keys()).contains_exactly_in_any_order(ContractLoader.verbs())


func test_an_unknown_verb_has_no_spec() -> void:
	var params: VerbParams = load(DEFAULT_VERB_PARAMS)
	assert_object(params.get_spec("flourish")).is_null()


## B3's acceptance that the base table is never the thing the oracle edits
## (D-VERBMOD). The player is added to the tree so `VerbController._ready` runs
## and the controller holds its own `duplicate(true)` — a controller that never
## entered the tree still points at the shared preload, and "the base is
## untouched" would then be a claim about the same object twice.
func test_verb_modifiers_leave_the_resource_untouched() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player("player:table"))
	add_child(player)
	var modifiers := {}
	for verb in EXPECTED:
		modifiers[verb] = {
			"cost": 7.0,
			"range": 13.0,
			"cooldown_turns": 17.0,
			"power": 19.0,
		}

	player.verb_controller.apply_verb_modifiers(modifiers)

	_assert_matches_expected(player.verb_controller.verb_params, "the per-actor copy")
	_assert_matches_expected(load(DEFAULT_VERB_PARAMS), "the shared default resource")


func _assert_matches_expected(params: VerbParams, where: String) -> void:
	for verb in EXPECTED:
		var spec: VerbSpec = params.get_spec(verb)
		var row: Array = EXPECTED[verb]
		var actual := [spec.cost, spec.range, spec.cooldown_turns, spec.power]
		(
			assert_array(actual)
			. override_failure_message(
				"%s moved on %s: expected %s, got %s" % [where, verb, str(row), str(actual)]
			)
			. is_equal(row)
		)
