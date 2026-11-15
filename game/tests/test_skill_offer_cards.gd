extends GdUnitTestSuite

## The text of a skill-offer card (RFC 0017 S1, B1 #1066): an `upgrade` candidate
## reads as an evolution or a fusion that names its parents, and a candidate with
## no `upgrade` reads exactly as it did before. Pure text: no screen, no arena.
## The wording is the suite's pin; the contract fixture is the candidate source.

const OFFER_FIXTURE := "172_offer_with_evolve_and_fuse_upgrades.json"
const EFFECTS := "Intimidate +3%"

var _candidates: Array = []


func before_test() -> void:
	var frame := ContractFixtures.link_message_fixture(self, "valid", OFFER_FIXTURE)
	_candidates = frame["payload"]["candidates"]


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_the_strings_are_pinned_verbatim() -> void:
	assert_str(SkillOfferCards.HEADER).is_equal("Skill offer")
	assert_str(SkillOfferCards.LABEL_EVOLVE).is_equal("Evolve")
	assert_str(SkillOfferCards.LABEL_FUSE).is_equal("Fuse")
	assert_str(SkillOfferCards.LABEL_REPLACES).is_equal("Replaces")
	assert_str(SkillOfferCards.status_line(2)).is_equal("Skill offer   •   2 waiting")
	assert_str(SkillOfferCards.status_line(0)).is_equal("Skill offer   •   0 waiting")


func test_only_a_candidate_with_an_upgrade_is_an_upgrade() -> void:
	assert_bool(SkillOfferCards.is_upgrade(_candidates[0])).is_false()
	assert_bool(SkillOfferCards.is_upgrade(_candidates[1])).is_true()
	assert_bool(SkillOfferCards.is_upgrade(_candidates[2])).is_true()
	assert_bool(SkillOfferCards.is_upgrade({"id": "skill:canned", "label": "x"})).is_false()


func test_an_evolve_card_names_its_parent_the_new_name_and_the_effects() -> void:
	var held := [{"id": "skill:held-look", "name": "Held Look"}]
	var names := SkillOfferCards.parent_names(["skill:held-look"], held)

	var text := SkillOfferCards.card_text(_candidates[1], names, EFFECTS)

	assert_str(text).is_equal("Evolve Held Look into Held Gaze\n%s\nReplaces Held Look" % EFFECTS)


func test_a_fuse_card_names_both_parents_in_elder_younger_order() -> void:
	var held := [
		{"id": "skill:answering-cut", "name": "Answering Cut"},
		{"id": "skill:tide-step", "name": "Tide Step"},
	]
	var names := SkillOfferCards.parent_names(["skill:tide-step", "skill:answering-cut"], held)

	var text := SkillOfferCards.card_text(_candidates[2], names, EFFECTS)

	assert_array(names).is_equal(["Tide Step", "Answering Cut"])
	assert_str(text).is_equal(
		(
			"Fuse Tide Step + Answering Cut into Undertow\n%s\nReplaces Tide Step, Answering Cut"
			% EFFECTS
		)
	)


func test_an_unknown_parent_id_falls_back_to_the_id() -> void:
	var held := [{"id": "skill:tide-step", "name": "Tide Step"}]

	var names := SkillOfferCards.parent_names(["skill:tide-step", "skill:answering-cut"], held)

	assert_array(names).is_equal(["Tide Step", "skill:answering-cut"])
	assert_array(SkillOfferCards.parent_names(["skill:held-look"], [])).is_equal(
		["skill:held-look"]
	)


func test_an_upgrade_with_no_effects_line_has_no_blank_line() -> void:
	var names := ["Held Look"]

	var text := SkillOfferCards.card_text(_candidates[1], names, "")

	assert_str(text).is_equal("Evolve Held Look into Held Gaze\nReplaces Held Look")


func test_a_candidate_with_no_upgrade_is_left_to_the_ordinary_card() -> void:
	# The screen only delegates an upgrade; a new skill keeps its name-and-effects
	# card (the regression pin is the screen's own `_choice_text`, driven in
	# `test_level_up_upgrade_pick.gd`). The helper itself returns nothing for one.
	assert_str(SkillOfferCards.card_text(_candidates[0], [], EFFECTS)).is_empty()
