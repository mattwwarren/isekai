extends GdUnitTestSuite

## The runtime half of `MotifCatalog` (#781): documents of model-mined motifs the
## oracle sends with the grants that name them. A registration is refused unless
## its id begins `mined:` and is not a shipped id, so a frame can never shadow a
## shipped motif; a registered document is a copy, a second registration of the
## same id replaces the first, and `motif_ids()` stays the shipped ids only,
## because the floor generator draws a miniboss motif from it with a seeded rng.

const MINED_ID := "mined:strike_then_parry"
## A shipped-looking id the suite plants under the `mined:` prefix, so the
## collision branch is reachable: no shipped motif carries the prefix.
const PLANTED_ID := "mined:planted_for_the_collision_case"


func before_test() -> void:
	MotifCatalog.clear_mined()


func after_test() -> void:
	MotifCatalog._motifs.erase(PLANTED_ID)
	MotifCatalog.clear_mined()


func test_a_mined_id_is_accepted_and_resolves() -> void:
	var doc := _mined_doc()

	assert_bool(MotifCatalog.register_mined(doc)).is_true()

	assert_dict(MotifCatalog.document_for(MINED_ID)).is_equal(doc)


func test_an_id_without_the_mined_prefix_is_refused() -> void:
	var doc := _mined_doc({"id": "strike_then_parry"})

	await _assert_refused(
		doc, "motif_catalog: refused runtime motif strike_then_parry: not a mined: id"
	)

	assert_dict(MotifCatalog.document_for("strike_then_parry")).is_empty()


func test_a_shipped_id_is_refused_and_keeps_its_document() -> void:
	var shipped := MotifCatalog.document_for("dodge_burst").duplicate(true)
	assert_dict(shipped).is_not_empty()
	var doc := _mined_doc({"id": "dodge_burst"})

	await _assert_refused(doc, "motif_catalog: refused runtime motif dodge_burst: not a mined: id")

	assert_dict(MotifCatalog.document_for("dodge_burst")).is_equal(shipped)


func test_an_id_that_collides_with_a_shipped_one_is_refused() -> void:
	var planted := _mined_doc({"id": PLANTED_ID, "threshold": 99.0})
	MotifCatalog._motifs[PLANTED_ID] = planted
	var doc := _mined_doc({"id": PLANTED_ID})

	await _assert_refused(
		doc, "motif_catalog: refused runtime motif %s: collides with a shipped trigger" % PLANTED_ID
	)

	assert_dict(MotifCatalog.document_for(PLANTED_ID)).is_equal(planted)


func test_a_second_registration_of_the_same_id_replaces_the_first() -> void:
	assert_bool(MotifCatalog.register_mined(_mined_doc())).is_true()
	var later := _mined_doc({"threshold": 9.0})

	assert_bool(MotifCatalog.register_mined(later)).is_true()

	assert_dict(MotifCatalog.document_for(MINED_ID)).is_equal(later)


func test_motif_ids_stays_the_shipped_ids() -> void:
	var before := MotifCatalog.motif_ids().duplicate()

	assert_bool(MotifCatalog.register_mined(_mined_doc())).is_true()

	assert_array(MotifCatalog.motif_ids()).is_equal(before)
	assert_array(MotifCatalog.motif_ids()).not_contains([MINED_ID])


func test_clear_mined_forgets_every_registration_and_no_shipped_motif() -> void:
	var shipped_ids := MotifCatalog.motif_ids().duplicate()
	assert_bool(MotifCatalog.register_mined(_mined_doc())).is_true()

	MotifCatalog.clear_mined()

	assert_dict(MotifCatalog.document_for(MINED_ID)).is_empty()
	assert_array(MotifCatalog.motif_ids()).is_equal(shipped_ids)
	assert_dict(MotifCatalog.document_for("dodge_burst")).is_not_empty()


func test_a_stored_document_is_a_copy() -> void:
	var doc := _mined_doc()
	assert_bool(MotifCatalog.register_mined(doc)).is_true()

	doc["threshold"] = 1.0
	doc["pattern"]["max_gap_turns"] = 7

	var stored := MotifCatalog.document_for(MINED_ID)
	assert_float(float(stored["threshold"])).is_equal(6.0)
	assert_int(int(stored["pattern"]["max_gap_turns"])).is_equal(1)


## `register_mined` refuses `doc`, returns false and says `message`.
func _assert_refused(doc: Dictionary, message: String) -> void:
	var accepted := [true]
	await (
		assert_error(func() -> void: accepted[0] = MotifCatalog.register_mined(doc))
		. is_push_error(message)
	)
	assert_bool(accepted[0]).is_false()


## The motif of `68_grant_with_mined_motif.json`, any key overridden.
func _mined_doc(overrides: Dictionary = {}) -> Dictionary:
	var frame := ContractFixtures.link_message_fixture(
		self, "valid", "68_grant_with_mined_motif.json"
	)
	var doc: Dictionary = frame["payload"]["motif"]
	for key: String in overrides:
		doc[key] = overrides[key]
	return doc
