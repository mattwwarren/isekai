extends GdUnitTestSuite

# Every tunable number in B1 lives in a Resource, never as a literal in verb or
# movement code. This suite is the table's fixture: if a number moves, it moves
# here first.

const DEFAULT_VERB_PARAMS := "res://resources/defaults/verb_params.tres"

# verb -> [cost, window_ms, range, cooldown_ms, power]. An unused column is 0.
const EXPECTED := {
	"dodge": [22.0, 260, 140.0, 350, 0.0],
	"strike": [15.0, 120, 64.0, 420, 12.0],
	"block": [6.0, 0, 0.0, 0, 0.7],
	"parry": [10.0, 140, 0.0, 600, 0.0],
	"sprint": [4.0, 0, 0.0, 0, 0.0],
	"jump": [12.0, 380, 90.0, 150, 0.0],
	"crouch": [0.0, 0, 0.0, 0, 0.0],
	"sneak": [0.0, 0, 0.0, 0, 0.0],
	"observe": [3.0, 300, 260.0, 800, 0.0],
	"persuade": [18.0, 500, 200.0, 1400, 10.0],
	"intimidate": [20.0, 400, 220.0, 1400, 14.0],
	"deceive": [16.0, 600, 200.0, 1800, 12.0],
	"soothe": [14.0, 700, 180.0, 1600, 8.0],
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
		var actual := [spec.cost, spec.window_ms, spec.range, spec.cooldown_ms, spec.power]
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
			"window_ms": 11.0,
			"range": 13.0,
			"cooldown_ms": 17.0,
			"power": 19.0,
		}

	player.verb_controller.apply_verb_modifiers(modifiers)

	_assert_matches_expected(player.verb_controller.verb_params, "the per-actor copy")
	_assert_matches_expected(load(DEFAULT_VERB_PARAMS), "the shared default resource")


func _assert_matches_expected(params: VerbParams, where: String) -> void:
	for verb in EXPECTED:
		var spec: VerbSpec = params.get_spec(verb)
		var row: Array = EXPECTED[verb]
		var actual := [spec.cost, spec.window_ms, spec.range, spec.cooldown_ms, spec.power]
		(
			assert_array(actual)
			. override_failure_message(
				"%s moved on %s: expected %s, got %s" % [where, verb, str(row), str(actual)]
			)
			. is_equal(row)
		)
