extends GdUnitTestSuite

# What a let go may keep (RFC 0011 (proposed) B1a): the static `DownedKeep` rules
# over plain values — the cap, repeats, the held count, and a bought slot's
# price paid from the skills left unnamed. Ownership is the body's own check
# (`PlayerActor.can_keep_skills`); the RPC that applies both is
# `test_let_go_keeps_many.gd`.

const PRICE := 10.0


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


# --- The cap -----------------------------------------------------------------


## The contract's cap holds whatever the slots say: six names are refused even
## for a body that would otherwise hold them.
func test_six_names_are_refused_whatever_the_slots_say() -> void:
	var six := _names(6)

	assert_bool(DownedKeep.accepts(six, _owned(six), 5, true, PRICE, false)).is_false()
	assert_bool(DownedKeep.accepts(six, _owned(six), 10, true, PRICE, false)).is_false()
	assert_bool(DownedKeep.accepts(six, _owned(six), 5, true, 0.0, true)).is_false()


## Garbage past the cap is refused on the cap alone.
func test_six_garbage_names_are_refused() -> void:
	var garbage := PackedStringArray(["", "", "", "", "", ""])

	assert_bool(DownedKeep.accepts(garbage, [], 10, true, 0.0, false)).is_false()


func test_five_names_are_within_the_cap() -> void:
	var five := _names(5)

	assert_bool(DownedKeep.accepts(five, _owned(five), 5, true, PRICE, false)).is_true()


# --- Unbought keeps ----------------------------------------------------------


## Naming nothing is always a legal let go: the body keeps nothing.
func test_an_empty_list_is_accepted() -> void:
	assert_bool(DownedKeep.accepts(PackedStringArray(), [], 1, false, 0.0, false)).is_true()


func test_a_repeated_name_is_refused() -> void:
	var twice := PackedStringArray(["skill:a", "skill:a"])

	assert_bool(DownedKeep.accepts(twice, _owned(twice), 2, false, 0.0, false)).is_false()


func test_up_to_held_names_are_accepted_unbought() -> void:
	var two := _names(2)

	assert_bool(DownedKeep.accepts(_names(1), _owned(two), 2, false, 0.0, false)).is_true()
	assert_bool(DownedKeep.accepts(two, _owned(two), 2, false, 0.0, false)).is_true()


func test_more_names_than_held_are_refused_unbought() -> void:
	var three := _names(3)

	assert_bool(DownedKeep.accepts(three, _owned(three), 2, true, 0.0, false)).is_false()


## No `slots` object reads as one held: two names are one too many.
func test_one_held_refuses_two_names() -> void:
	var two := _names(2)

	assert_bool(DownedKeep.accepts(two, _owned(two), 1, false, 0.0, false)).is_false()


# --- Bought keeps ------------------------------------------------------------


## A buy is accepted only when buying is unlocked, the body holds fewer than the
## soft maximum, it names exactly one more than it holds, and the skills it does
## not name sum to the price.
func test_a_bought_keep_is_accepted_when_every_rule_holds() -> void:
	var named := _names(3)
	var owned := _owned(named, 1.0)
	owned.append(_entry("skill:paid", PRICE + 5.0))

	assert_bool(DownedKeep.accepts(named, owned, 2, true, PRICE, true)).is_true()


func test_a_bought_keep_paying_exactly_the_price_is_accepted() -> void:
	var named := _names(3)
	var owned := _owned(named, 50.0)
	owned.append(_entry("skill:paid-a", 4.0))
	owned.append(_entry("skill:paid-b", 6.0))

	assert_bool(DownedKeep.accepts(named, owned, 2, true, PRICE, true)).is_true()


func test_a_bought_keep_a_hair_under_the_price_is_refused() -> void:
	var named := _names(3)
	var owned := _owned(named, 50.0)
	owned.append(_entry("skill:paid", PRICE - 0.001))

	assert_bool(DownedKeep.accepts(named, owned, 2, true, PRICE, true)).is_false()


func test_a_locked_buy_is_refused() -> void:
	var named := _names(3)
	var owned := _owned(named)
	owned.append(_entry("skill:paid", 100.0))

	assert_bool(DownedKeep.accepts(named, owned, 2, false, PRICE, true)).is_false()


func test_a_buy_at_the_soft_maximum_is_refused() -> void:
	var named := _names(6)
	var owned := _owned(named)
	owned.append(_entry("skill:paid", 100.0))
	var five := _names(5)

	assert_bool(DownedKeep.accepts(named, owned, 5, true, PRICE, true)).is_false()
	assert_bool(DownedKeep.accepts(five, owned, 5, true, PRICE, true)).is_false()


func test_a_buy_naming_only_what_is_held_is_refused() -> void:
	var named := _names(2)
	var owned := _owned(_names(3))
	owned.append(_entry("skill:paid", 100.0))

	assert_bool(DownedKeep.accepts(named, owned, 2, true, PRICE, true)).is_false()


func test_a_buy_naming_two_more_than_held_is_refused() -> void:
	var named := _names(4)
	var owned := _owned(named)
	owned.append(_entry("skill:paid", 100.0))

	assert_bool(DownedKeep.accepts(named, owned, 2, true, PRICE, true)).is_false()


func test_a_buy_naming_nothing_is_refused() -> void:
	var owned := [_entry("skill:paid", 100.0)]

	assert_bool(DownedKeep.accepts(PackedStringArray(), owned, 0, true, 0.0, true)).is_false()
	assert_bool(DownedKeep.accepts(PackedStringArray(), owned, 1, true, 0.0, true)).is_false()


# --- unnamed_proficiency -----------------------------------------------------


func test_unnamed_proficiency_sums_only_the_skills_left_unnamed() -> void:
	var owned := [_entry("skill:a", 3.0), _entry("skill:b", 4.0), _entry("skill:c", 5.0)]

	(
		assert_float(DownedKeep.unnamed_proficiency(PackedStringArray(["skill:b"]), owned))
		. is_equal_approx(8.0, 0.001)
	)


func test_unnamed_proficiency_counts_a_negative_as_zero() -> void:
	var owned := [_entry("skill:a", -7.0), _entry("skill:b", 2.0)]

	(
		assert_float(DownedKeep.unnamed_proficiency(PackedStringArray(), owned))
		. is_equal_approx(2.0, 0.001)
	)


func test_unnamed_proficiency_reads_a_missing_proficiency_as_zero() -> void:
	var owned := [{"id": "skill:bare"}, _entry("skill:b", 2.5)]

	(
		assert_float(DownedKeep.unnamed_proficiency(PackedStringArray(), owned))
		. is_equal_approx(2.5, 0.001)
	)


# --- named_by_payer ----------------------------------------------------------


func test_named_by_payer_names_the_skill_on_a_let_go() -> void:
	(
		assert_array(DownedKeep.named_by_payer(DownedResolver.LET_GO, "skill:tide"))
		. is_equal(PackedStringArray(["skill:tide"]))
	)


func test_named_by_payer_names_nothing_without_a_skill() -> void:
	assert_array(DownedKeep.named_by_payer(DownedResolver.LET_GO, "")).is_empty()


func test_named_by_payer_names_nothing_for_any_other_option() -> void:
	for option: String in DownedResolver.OPTIONS:
		if option == DownedResolver.LET_GO:
			continue
		(
			assert_array(DownedKeep.named_by_payer(option, "skill:tide"))
			. override_failure_message("%s named a kept skill" % option)
			. is_empty()
		)


func _names(count: int) -> PackedStringArray:
	var names := PackedStringArray()
	for index: int in count:
		names.append("skill:%d" % index)
	return names


func _owned(named: PackedStringArray, proficiency := 1.0) -> Array:
	var owned: Array = []
	for skill_id: String in named:
		owned.append(_entry(skill_id, proficiency))
	return owned


func _entry(skill_id: String, proficiency: float) -> Dictionary:
	return {"actor": "player:1", "id": skill_id, "proficiency": proficiency}
