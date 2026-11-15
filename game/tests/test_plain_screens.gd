extends GdUnitTestSuite

## RFC 0018 A3 (#1080): no raw id and no hyphenated archetype slug reaches a
## screen. Driven through the surfaces with ids and slugs taken from the live
## sources (A3), so a roster change moves the input rather than a hand-typed list.

const MIN_HYPHENATED_SLUGS := 4


func before_test() -> void:
	EventSink.clear()


func test_enemy_with_no_persona_or_archetype_reads_enemy_not_its_id() -> void:
	var enemy := auto_free(TestSupport.make_enemy("enemy:husk_2")) as EnemySquare
	assert_str(StrikeAim.display_name(enemy)).is_equal("Enemy")
	assert_str(StrikeAim.display_name(enemy)).not_contains(":")


func test_non_enemy_with_no_persona_reads_npc_not_its_id() -> void:
	var npc := auto_free(TestSupport.make_npc("npc:bare_1")) as NPCSquare
	assert_str(StrikeAim.display_name(npc)).is_equal("NPC")
	assert_str(StrikeAim.display_name(npc)).not_contains(":")


## Every archetype slug the game can show, from its three live sources: the
## generator's roster constants, the oracle-generated stat-block fixture, and
## every `archetype` in the floor fixtures.
func test_every_live_archetype_slug_reads_without_a_hyphen_or_underscore() -> void:
	var slugs := _live_archetype_slugs()
	var hyphenated := 0
	for slug: String in slugs:
		if slug.contains("-"):
			hyphenated += 1
		var label := VerbTelegraphComponent.archetype_display_name(slug)
		assert_str(label).override_failure_message("no label for %s" % slug).is_not_empty()
		assert_str(label).override_failure_message("slug leaks in %s" % slug).not_contains("-")
		assert_str(label).override_failure_message("slug leaks in %s" % slug).not_contains("_")
	(
		assert_int(hyphenated)
		. override_failure_message("the guard went vacuous: %d hyphenated slugs" % hyphenated)
		. is_greater_equal(MIN_HYPHENATED_SLUGS)
	)


func test_hyphenated_archetypes_read_as_title_case_words() -> void:
	assert_str(VerbTelegraphComponent.archetype_display_name("kennel-hound")).is_equal(
		"Kennel Hound"
	)
	assert_str(VerbTelegraphComponent.archetype_display_name("the-warden")).is_equal("The Warden")
	assert_str(VerbTelegraphComponent.archetype_display_name("husk")).is_equal("Husk")


func test_checkpoint_button_reads_its_floor_not_its_key() -> void:
	assert_str(WarpMenu.label_for("2:room:3")).is_equal("Floor 2")
	assert_str(WarpMenu.label_for("10:room:1")).is_equal("Floor 10")
	assert_str(WarpMenu.label_for("junk")).is_equal("Checkpoint")
	for key: String in ["2:room:3", "10:room:1"]:
		assert_str(WarpMenu.label_for(key)).not_contains("room")
		(
			assert_bool(RegEx.create_from_string("^\\d+:").search(WarpMenu.label_for(key)) == null)
			. is_true()
		)


func test_downed_option_labels_are_sentence_case_and_let_go_has_no_result_line() -> void:
	assert_str(DownedResult.option_label("call_out")).is_equal("Call out")
	assert_str(DownedResult.option_label("let_go")).is_equal("Let go")
	assert_str(DownedResult.option_label("struggle")).is_equal("Struggle")
	assert_bool(DownedResult._LABELS.has("let_go")).is_false()


## Every archetype slug the game names, read live (A3): the roster constants,
## the stat-block fixture's `bias_by_archetype` keys, and every floor fixture's
## `archetype` values.
func _live_archetype_slugs() -> Array[String]:
	var slugs: Array[String] = []
	for slug: String in LocalFloorGenerator.HOSTILE_ARCHETYPES:
		slugs.append(slug)
	for slug: String in LocalFloorGenerator.BOSS_ARCHETYPES:
		slugs.append(slug)
	var stat_path := "%s/fixtures/stat_block/01_tables.json" % ContractLoader.contract_dir()
	var stat_doc: Variant = ContractLoader.read_json(stat_path)
	if stat_doc is Dictionary and (stat_doc as Dictionary).get("bias_by_archetype") is Dictionary:
		for key: Variant in (stat_doc["bias_by_archetype"] as Dictionary).keys():
			slugs.append(String(key))
	for path: String in ContractFixtures.fixture_paths(self, "floor", "valid"):
		_collect_archetypes(ContractFixtures.load_doc(self, path), slugs)
	var unique: Array[String] = []
	for slug: String in slugs:
		if not slug.is_empty() and not unique.has(slug):
			unique.append(slug)
	return unique


func _collect_archetypes(node: Variant, into: Array[String]) -> void:
	if node is Dictionary:
		for key: Variant in node:
			if key == "archetype" and node[key] is String:
				into.append(String(node[key]))
			else:
				_collect_archetypes(node[key], into)
	elif node is Array:
		for item: Variant in node:
			_collect_archetypes(item, into)
