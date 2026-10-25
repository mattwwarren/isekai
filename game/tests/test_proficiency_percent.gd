extends GdUnitTestSuite

## The displayed proficiency percent (#784): a skill's proficiency rounded half
## away from zero, Godot's `roundi`, which the Build screen line shows. The
## oracle decides when to push a skill's figure by the same rounding
## (`round_half_away_from_zero`), and the shared golden vectors in
## `contract/fixtures/proficiency_percent/` hold the two equal, as D-GAP holds
## the gap curve. Read from the dev tree, as `test_gap_curve.gd` reads its
## vectors: `scripts/sync-game-contract.sh` does not bundle the directory.

const VECTORS_DIR := "%s/fixtures/proficiency_percent"
const VECTORS_FILE := "01_vectors.json"
const HINT := "the displayed-percent vectors; see contract/README.md"
## `"%.0f" % p` at the exact halves, measured on Godot 4.7.2: printf rounds a tie
## to even. A pin, so an engine upgrade that changes it fails loudly. Nothing
## depends on it: the Build line rounds with `roundi`.
const PRINTF_ZERO_DECIMALS := [[0.5, "0"], [1.5, "2"], [2.5, "2"], [90.5, "90"], [99.5, "100"]]

var _player: PlayerActor


func before_test() -> void:
	SkillLedger.clear()
	_player = auto_free(TestSupport.make_player())


func after_test() -> void:
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_the_directory_holds_only_the_vectors() -> void:
	ContractFixtures.assert_vectors_dir_holds_only(self, VECTORS_DIR, VECTORS_FILE, HINT)


func test_roundi_gives_every_golden_percent() -> void:
	var cases := _cases()
	assert_array(cases).is_not_empty()
	for case: Dictionary in cases:
		var proficiency := float(case["proficiency"])
		(
			assert_int(roundi(proficiency))
			. override_failure_message("roundi(%s)" % str(proficiency))
			. is_equal(int(case["percent"]))
		)


func test_the_build_line_shows_every_golden_percent() -> void:
	var run: RunState = auto_free(RunState.new())
	for case: Dictionary in _cases():
		SkillLedger.clear()
		LedgerSupport.grant_skill(self, _player.actor_id, "skill:tide", float(case["proficiency"]))
		assert_array(run.build_summary(_player)).contains(
			["LLM: Tide Step (%d%%)" % int(case["percent"])]
		)


func test_printf_zero_decimals_rounds_a_tie_to_even() -> void:
	for pair: Array in PRINTF_ZERO_DECIMALS:
		assert_str("%.0f" % float(pair[0])).is_equal(str(pair[1]))


func _cases() -> Array:
	var doc: Variant = ContractLoader.read_json(
		"%s/%s" % [VECTORS_DIR % ContractLoader.contract_dir(), VECTORS_FILE]
	)
	if not doc is Dictionary:
		return []
	return doc.get("cases", [])
