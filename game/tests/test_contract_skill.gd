extends GdUnitTestSuite

# The motif, effect and skill documents a skill is invented from, each swept
# against its golden fixtures. Split out of `test_contract_loader.gd` by
# document (#712).


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_motif_fixtures() -> void:
	ContractFixtures.assert_fixture_verdicts(self, "motif")


func test_effect_fixtures() -> void:
	ContractFixtures.assert_fixture_verdicts(self, "effect")


func test_skill_fixtures() -> void:
	ContractFixtures.assert_fixture_verdicts(self, "skill")
