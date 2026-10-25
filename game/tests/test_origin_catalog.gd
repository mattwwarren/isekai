extends GdUnitTestSuite

## The First Loan's shipped payload is the one authored skill list in the game,
## so it is held to the same standard an oracle grant is held to: every rite is
## a valid Skill document, every trigger resolves against a shipped motif, and
## every leaning names an upgrade this build actually applies. A loan that fails
## any of those is a starting choice that quietly does nothing.


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_the_payload_is_offerable() -> void:
	assert_bool(OriginCatalog.is_offerable()).is_true()
	assert_array(OriginCatalog.leanings()).is_not_empty()
	assert_array(OriginCatalog.rites()).is_not_empty()


func test_every_rite_is_a_valid_skill_document() -> void:
	for rite: Dictionary in OriginCatalog.rites():
		(
			assert_array(ContractLoader.validate("skill", rite))
			. override_failure_message("rite %s is off contract" % String(rite.get("id", "?")))
			. is_empty()
		)


func test_every_rite_triggers_on_a_shipped_motif() -> void:
	for rite: Dictionary in OriginCatalog.rites():
		var trigger := String(rite.get("trigger", ""))
		(
			assert_dict(MotifCatalog.document_for(trigger))
			. override_failure_message(
				"rite %s triggers on unknown motif %s" % [String(rite.get("id", "?")), trigger]
			)
			. is_not_empty()
		)


## A loan that starts at full strength would not be a loan. Proficiency zero is
## what makes `EffectInterpreter` express it at `EFFECT_SCALE_MIN`, so the rite
## only reaches its authored value in a body that has earned it.
func test_every_rite_starts_unearned() -> void:
	for rite: Dictionary in OriginCatalog.rites():
		assert_float(float(rite.get("proficiency", -1.0))).is_equal(0.0)
		assert_str(String(rite.get("decay_class", ""))).is_equal("fast")


func test_every_leaning_names_an_upgrade_this_build_applies() -> void:
	var known: Array = []
	for definition: Dictionary in RunUpgrades.UPGRADE_DEFS:
		known.append(String(definition["id"]))
	for leaning: Dictionary in OriginCatalog.leanings():
		(
			assert_array(known)
			. override_failure_message(
				(
					"leaning %s names unknown upgrade %s"
					% [String(leaning.get("id", "?")), String(leaning.get("upgrade", "?"))]
				)
			)
			. contains([String(leaning.get("upgrade", ""))])
		)


func test_an_unknown_id_is_an_empty_entry_rather_than_an_error() -> void:
	assert_dict(OriginCatalog.leaning_for("leaning:nothing")).is_empty()
	assert_dict(OriginCatalog.rite_for("skill:loan:nothing")).is_empty()


## The catalog hands out copies. A screen that annotates or reorders its offer
## must not edit what the next screen reads.
func test_the_catalog_hands_out_copies() -> void:
	var first: Array = OriginCatalog.leanings()
	assert_array(first).is_not_empty()
	(first[0] as Dictionary)["name"] = "mutated"
	assert_str(String((OriginCatalog.leanings()[0] as Dictionary)["name"])).is_not_equal("mutated")
