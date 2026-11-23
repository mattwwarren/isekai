extends GdUnitTestSuite

# What a let go may keep (RFC 0011 B1a): the static `DownedKeep` rules
# over plain values — the cap, repeats, the held count, and a bought slot's
# price paid from the skills left unnamed. Ownership is the body's own check
# (`PlayerActor.can_keep_skills`); the RPC that applies both is
# `test_let_go_keeps_many.gd`.
#
# B1b's pure halves live here too, over the same plain values: whether a buy is
# possible at all, the keep row both surfaces share (`DownedKeepRow`), the slots
# accessor it reads (`RunSlots.entry_for`), and the touch row's static layout
# (`TouchKeepLayout`). The surfaces themselves are `test_downed_let_go.gd` (the
# panel) and `test_downed_keep_touch.gd` (touch).

const PRICE := 10.0
## The smallest supported viewport, where every touch layout case is pinned.
const VIEW := Vector2(1152.0, 648.0)
## Six names of twelve characters: the widest keep a held-6 body can name.
const TWELVE_CHAR_NAMES := [
	"Abcdefghijkl",
	"Bcdefghijklm",
	"Cdefghijklmn",
	"Defghijklmno",
	"Efghijklmnop",
	"Fghijklmnopq",
]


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

	assert_float(DownedKeep.unnamed_proficiency(PackedStringArray(), owned)).is_equal_approx(
		2.0, 0.001
	)


func test_unnamed_proficiency_reads_a_missing_proficiency_as_zero() -> void:
	var owned := [{"id": "skill:bare"}, _entry("skill:b", 2.5)]

	assert_float(DownedKeep.unnamed_proficiency(PackedStringArray(), owned)).is_equal_approx(
		2.5, 0.001
	)


# --- named_by_payer ----------------------------------------------------------


func test_named_by_payer_names_the_skill_on_a_let_go() -> void:
	assert_array(DownedKeep.named_by_payer(DownedResolver.LET_GO, "skill:tide")).is_equal(
		PackedStringArray(["skill:tide"])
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


# --- buy_possible --------------------------------------------------------------


## The best case any buy can reach: everything but the `held + 1` least
## proficient skills pays. Here 55 less the two smallest (5 and 20) is 30.
func test_buy_possible_when_the_best_unnamed_sum_covers_the_price() -> void:
	var owned := [_entry("skill:a", 5.0), _entry("skill:b", 20.0), _entry("skill:c", 30.0)]

	assert_bool(DownedKeep.buy_possible(owned, 1, true, 30.0)).is_true()
	assert_bool(DownedKeep.buy_possible(owned, 1, true, 31.0)).is_false()


func test_buy_possible_is_false_when_locked() -> void:
	var owned := _owned(_names(4), 100.0)

	assert_bool(DownedKeep.buy_possible(owned, 1, false, 1.0)).is_false()
	assert_bool(DownedKeep.buy_possible(owned, 1, true, 1.0)).is_true()


func test_buy_possible_is_false_at_the_soft_maximum() -> void:
	var owned := _owned(_names(6), 100.0)

	assert_bool(DownedKeep.buy_possible(owned, 5, true, 1.0)).is_false()
	assert_bool(DownedKeep.buy_possible(owned, 4, true, 1.0)).is_true()


func test_buy_possible_is_false_when_owned_does_not_exceed_held() -> void:
	assert_bool(DownedKeep.buy_possible(_owned(_names(2), 100.0), 2, true, 0.0)).is_false()
	assert_bool(DownedKeep.buy_possible(_owned(_names(3), 100.0), 2, true, 0.0)).is_true()


## Three skills below zero pay nothing rather than owing: with them clipped the
## best unnamed sum is 10, which a raw sum (-40) would refuse.
func test_buy_possible_counts_negative_proficiency_as_nothing() -> void:
	var owned := [
		_entry("skill:a", -50.0),
		_entry("skill:b", -50.0),
		_entry("skill:c", -50.0),
		_entry("skill:d", 10.0),
	]

	assert_bool(DownedKeep.buy_possible(owned, 1, true, 10.0)).is_true()
	assert_bool(DownedKeep.buy_possible(owned, 1, true, 10.5)).is_false()


## R1: a buy is offered exactly when some selection of `held + 1` names would
## be accepted, never when no selection can satisfy it.
func test_buy_possible_agrees_with_accepts() -> void:
	var owned := [
		_entry("skill:a", 4.0),
		_entry("skill:b", 7.0),
		_entry("skill:c", 1.0),
		_entry("skill:d", 12.0),
	]
	for held: int in [1, 2, 3, 4]:
		for price: float in [0.0, 5.0, 11.0, 13.0, 19.0, 24.0]:
			var satisfiable := false
			for mask: int in 1 << owned.size():
				var named := PackedStringArray()
				for bit: int in owned.size():
					if mask & (1 << bit):
						named.append(String(owned[bit]["id"]))
				if named.size() == held + 1:
					satisfiable = (
						satisfiable or DownedKeep.accepts(named, owned, held, true, price, true)
					)
			(
				assert_bool(DownedKeep.buy_possible(owned, held, true, price))
				. override_failure_message("held %d price %.0f" % [held, price])
				. is_equal(satisfiable)
			)


# --- DownedKeepRow -------------------------------------------------------------


## #348: entries are sentinels, so a skill whose id is "buy" is a skill, never
## the buy toggle, and neither ever equals a payer-row entry.
func test_entries_are_sentinels_so_a_skill_named_buy_is_not_the_buy_toggle() -> void:
	assert_bool(_skill("buy") == DownedKeepRow.buy_entry()).is_false()
	assert_bool(_skill("") == DownedKeepRow.buy_entry()).is_false()
	var ids: Array[String] = ["buy"]
	for entry: Dictionary in [_skill("buy"), DownedKeepRow.buy_entry()]:
		for payer: Dictionary in DownedResolver.source_entries(ids):
			assert_bool(entry == payer).is_false()
	var owned := [_entry("buy", 30.0), _entry("skill:b", 30.0), _entry("skill:c", 30.0)]
	var row := _row(_slots(1, true, 10.0), owned)

	assert_bool(row.toggle(_skill("buy"))).is_true()
	assert_array(row.named()).is_equal(PackedStringArray(["buy"]))
	assert_bool(row.buy).is_false()
	assert_bool(row.toggle(DownedKeepRow.buy_entry())).is_true()
	assert_bool(row.buy).is_true()
	assert_array(row.named()).is_equal(PackedStringArray(["buy"]))
	var payer := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "skill:b")
	assert_bool(row.toggle(payer)).is_false()


## The unchanged path (R4, superseding its grep): one held and no buy on offer,
## with no slots object or a locked one, the row is hidden and sends exactly
## what the payer row always has.
func test_hidden_when_held_one_and_no_offer() -> void:
	var owned := [_entry("skill:tide", 30.0), _entry("skill:ember", 30.0)]
	for slots: Dictionary in [{}, _slots(1, false, 0.0)]:
		var row := _row(slots, owned)

		assert_bool(row.shown()).is_false()
		assert_array(row.entries()).is_empty()
		assert_bool(row.can_let_go()).is_true()
		assert_bool(row.toggle_skill("skill:tide")).is_false()
		assert_bool(row.toggle_buy()).is_false()
		for option: String in DownedResolver.OPTIONS:
			for skill_id: String in ["skill:tide", ""]:
				(
					assert_array(row.list_for(option, skill_id))
					. override_failure_message("%s with %s" % [option, skill_id])
					. is_equal(DownedKeep.named_by_payer(option, skill_id))
				)
			assert_bool(row.bought_for(option)).is_false()


func test_held_two_names_in_click_order_and_caps_at_two() -> void:
	var owned := _owned(PackedStringArray(["skill:a", "skill:b", "skill:c"]), 5.0)
	var row := _row(_slots(2, false, 0.0), owned)
	assert_bool(row.shown()).is_true()

	assert_bool(row.toggle_skill("skill:c")).is_true()
	assert_bool(row.toggle_skill("skill:a")).is_true()
	assert_bool(row.toggle_skill("skill:b")).is_false()

	assert_array(row.named()).is_equal(PackedStringArray(["skill:c", "skill:a"]))
	assert_int(row.order_of(_skill("skill:c"))).is_equal(1)
	assert_int(row.order_of(_skill("skill:a"))).is_equal(2)
	assert_int(row.order_of(_skill("skill:b"))).is_equal(0)
	assert_bool(row.is_on(_skill("skill:a"))).is_true()
	assert_bool(row.is_on(_skill("skill:b"))).is_false()

	assert_bool(row.toggle_skill("skill:c")).is_true()
	assert_array(row.named()).is_equal(PackedStringArray(["skill:a"]))
	assert_bool(row.toggle(_skill("skill:b"))).is_true()
	assert_array(row.named()).is_equal(PackedStringArray(["skill:a", "skill:b"]))


func test_toggling_a_skill_the_body_does_not_own_or_empty_is_refused() -> void:
	var row := _row(_slots(2, false, 0.0), _owned(PackedStringArray(["skill:a"]), 5.0))

	assert_bool(row.toggle_skill("skill:stranger")).is_false()
	assert_bool(row.toggle_skill("")).is_false()
	assert_bool(row.toggle(_skill(""))).is_false()
	assert_bool(row.toggle({})).is_false()
	assert_array(row.named()).is_empty()


## The buy is offered only while some selection could pay for it: unlocked,
## under the soft maximum, and with enough left over once `held + 1` are kept.
func test_buy_entry_exists_only_when_the_buy_is_possible() -> void:
	var short := [_entry("skill:a", 30.0), _entry("skill:b", 1.0), _entry("skill:c", 1.0)]
	(
		assert_bool(_row(_slots(2, true, PRICE), short).entries().has(DownedKeepRow.buy_entry()))
		. is_false()
	)

	var enough := short + [_entry("skill:d", 30.0)]
	var offered := _row(_slots(2, true, PRICE), enough).entries()
	assert_int(offered.size()).is_equal(5)
	assert_dict(offered[-1]).is_equal(DownedKeepRow.buy_entry())
	var locked := _row(_slots(2, false, PRICE), enough)
	assert_bool(locked.entries().has(DownedKeepRow.buy_entry())).is_false()
	var at_five := _row(_slots(5, true, 0.0), _owned(_names(6), 100.0))
	assert_bool(at_five.shown()).is_true()
	assert_bool(at_five.entries().has(DownedKeepRow.buy_entry())).is_false()
	var held_one := _row(_slots(1, true, PRICE), enough)
	assert_bool(held_one.shown()).is_true()
	assert_bool(held_one.entries().has(DownedKeepRow.buy_entry())).is_true()


## Click order is kept, so turning the buy off keeps the first `held` names.
func test_toggle_buy_raises_the_cap_and_toggling_off_drops_the_later_names() -> void:
	var owned := _owned(PackedStringArray(["skill:a", "skill:b", "skill:c"]), 30.0)
	var row := _row(_slots(1, true, PRICE), owned)

	assert_bool(row.toggle_buy()).is_true()
	assert_bool(row.buy).is_true()
	assert_bool(row.toggle_skill("skill:b")).is_true()
	assert_bool(row.toggle_skill("skill:a")).is_true()
	assert_bool(row.toggle_skill("skill:c")).is_false()
	assert_array(row.named()).is_equal(PackedStringArray(["skill:b", "skill:a"]))

	assert_bool(row.toggle_buy()).is_true()
	assert_bool(row.buy).is_false()
	assert_array(row.named()).is_equal(PackedStringArray(["skill:b"]))
	var locked := _row(_slots(2, false, PRICE), owned)
	assert_bool(locked.toggle_buy()).is_false()
	assert_bool(locked.buy).is_false()


func test_can_let_go_needs_exactly_held_plus_one_when_buying_and_the_unnamed_sum() -> void:
	var owned := [
		_entry("skill:a", 30.0),
		_entry("skill:b", 30.0),
		_entry("skill:c", 8.0),
		_entry("skill:d", 5.0),
	]
	var row := _row(_slots(1, true, 15.0), owned)
	row.toggle_buy()

	row.toggle_skill("skill:a")
	assert_bool(row.can_let_go()).is_false()
	row.toggle_skill("skill:b")
	assert_bool(row.can_let_go()).is_false()
	row.toggle_skill("skill:b")
	row.toggle_skill("skill:c")
	assert_bool(row.can_let_go()).is_true()
	assert_array(row.list_for(DownedResolver.LET_GO, "")).is_equal(
		PackedStringArray(["skill:a", "skill:c"])
	)
	assert_bool(row.bought_for(DownedResolver.LET_GO)).is_true()


## R6: a held-2 body that names nothing is a legal let go, and nothing is named
## for it before the player names something.
func test_an_empty_keep_row_with_held_two_is_a_legal_let_go() -> void:
	var row := _row(_slots(2, false, 0.0), _owned(PackedStringArray(["skill:a", "skill:b"]), 5.0))

	assert_array(row.named()).is_empty()
	assert_bool(row.can_let_go()).is_true()
	assert_array(row.list_for(DownedResolver.LET_GO, "skill:a")).is_empty()
	assert_bool(row.bought_for(DownedResolver.LET_GO)).is_false()


func test_sync_prunes_ids_the_body_no_longer_owns() -> void:
	var row := _row(_slots(2, false, 0.0), _owned(PackedStringArray(["skill:a", "skill:b"]), 5.0))
	row.toggle_skill("skill:a")
	row.toggle_skill("skill:b")

	row.sync(_slots(2, false, 0.0), _owned(PackedStringArray(["skill:b"]), 5.0))

	assert_array(row.named()).is_equal(PackedStringArray(["skill:b"]))


## R1: a skill-paid option that lowers proficiency can make the buy impossible;
## the toggle clears and the names past `held` go with it.
func test_sync_clears_the_buy_when_it_stops_being_possible() -> void:
	var owned := [
		_entry("skill:a", 12.0),
		_entry("skill:b", 1.0),
		_entry("skill:c", 1.0),
		_entry("skill:d", 1.0),
	]
	var row := _row(_slots(2, true, PRICE), owned)
	row.toggle_buy()
	for skill_id: String in ["skill:b", "skill:c", "skill:d"]:
		row.toggle_skill(skill_id)
	assert_bool(row.can_let_go()).is_true()

	owned[0] = _entry("skill:a", 9.0)
	row.sync(_slots(2, true, PRICE), owned)

	assert_bool(row.buy).is_false()
	assert_bool(row.entries().has(DownedKeepRow.buy_entry())).is_false()
	assert_array(row.named()).is_equal(PackedStringArray(["skill:b", "skill:c"]))


## A held-1 row shown only for its buy hides when the buy goes, and drops what
## it named, so let go falls back to the payer row.
func test_sync_clears_names_when_the_row_stops_being_shown() -> void:
	var owned := [_entry("skill:a", 12.0), _entry("skill:b", 1.0), _entry("skill:c", 1.0)]
	var row := _row(_slots(1, true, PRICE), owned)
	row.toggle_buy()
	row.toggle_skill("skill:b")
	row.toggle_skill("skill:c")

	owned[0] = _entry("skill:a", 9.0)
	row.sync(_slots(1, true, PRICE), owned)

	assert_bool(row.shown()).is_false()
	assert_bool(row.buy).is_false()
	assert_array(row.named()).is_empty()
	assert_array(row.list_for(DownedResolver.LET_GO, "skill:a")).is_equal(
		PackedStringArray(["skill:a"])
	)


## R4: once shown, the row is the only source of the let-go list.
func test_list_for_uses_only_the_row_once_shown() -> void:
	var owned := _owned(PackedStringArray(["skill:a", "skill:b", "skill:c", "skill:d"]), 30.0)
	var row := _row(_slots(2, true, PRICE), owned)
	row.toggle_skill("skill:a")

	assert_array(row.list_for(DownedResolver.LET_GO, "skill:b")).is_equal(
		PackedStringArray(["skill:a"])
	)
	assert_array(row.list_for(DownedResolver.STRUGGLE, "skill:b")).is_empty()
	assert_bool(row.bought_for(DownedResolver.LET_GO)).is_false()
	row.toggle_buy()
	assert_bool(row.bought_for(DownedResolver.LET_GO)).is_true()
	assert_bool(row.bought_for(DownedResolver.STRUGGLE)).is_false()


## Touch has room for a fixed number of circles; a buy on offer keeps its own.
func test_entries_limit_reserves_the_buy_slot() -> void:
	var owned := _owned(_names(14), 10.0)
	var offered := _row(_slots(2, true, 1.0), owned)
	var limited := offered.entries(12)

	assert_int(limited.size()).is_equal(12)
	assert_dict(limited[-1]).is_equal(DownedKeepRow.buy_entry())
	assert_dict(limited[10]).is_equal(_skill("skill:10"))
	assert_int(offered.entries().size()).is_equal(15)
	var locked := _row(_slots(2, false, 1.0), owned).entries(12)
	assert_int(locked.size()).is_equal(12)
	assert_bool(locked.has(DownedKeepRow.buy_entry())).is_false()


func test_reset_clears_everything() -> void:
	var row := _buy_row(PRICE)
	assert_bool(row.shown()).is_true()

	row.reset()

	assert_array(row.named()).is_empty()
	assert_bool(row.buy).is_false()
	assert_bool(row.shown()).is_false()
	assert_array(row.entries()).is_empty()
	assert_float(row.price()).is_equal_approx(0.0, 0.001)


func test_status_line_is_keeping_nothing_for_an_empty_row() -> void:
	var row := _row(_slots(2, false, 0.0), _owned(PackedStringArray(["skill:a", "skill:b"]), 5.0))

	assert_str(row.status_line()).is_equal(DownedKeepRow.STATUS_NOTHING)


func test_status_line_names_the_skills_by_name_in_click_order() -> void:
	var owned := [
		_entry("skill:a", 5.0, "Tide"),
		_entry("skill:b", 5.0, "Ember"),
		_entry("skill:c", 5.0, "Gale"),
	]
	var row := _row(_slots(2, false, 0.0), owned)
	row.toggle_skill("skill:c")
	row.toggle_skill("skill:a")

	assert_str(row.name_of(_skill("skill:c"))).is_not_equal("skill:c")
	assert_str(row.name_of(_skill("skill:a"))).is_equal("Tide")
	assert_str(row.status_line()).is_equal(DownedKeepRow.STATUS_LINE % "Gale, Tide")


func test_status_line_with_the_buy_on_names_held_plus_one() -> void:
	var row := _buy_row(PRICE)

	assert_str(row.name_of(_skill("skill:tide"))).is_not_equal("skill:tide")
	assert_str(row.status_line()).is_equal(DownedKeepRow.STATUS_LINE % "Tide, Ember, Gale")


func test_a_shown_row_with_no_skills_has_no_entries_but_still_has_a_status_line() -> void:
	var row := _row(_slots(2, false, 0.0), [])

	assert_bool(row.shown()).is_true()
	assert_array(row.entries()).is_empty()
	assert_str(row.status_line()).is_equal(DownedKeepRow.STATUS_NOTHING)


# --- RunSlots.entry_for --------------------------------------------------------


func test_entry_for_is_empty_when_absent() -> void:
	var by_actor := {}
	assert_dict(RunSlots.entry_for(by_actor, "player:1")).is_empty()

	RunSlots.store(by_actor, "player:2", _slots(2, true, 5.0))

	assert_dict(RunSlots.entry_for(by_actor, "player:1")).is_empty()


func test_entry_for_returns_a_copy_of_the_stored_entry() -> void:
	var by_actor := {}
	RunSlots.store(by_actor, "player:1", _slots(2, true, 5.0))

	var entry := RunSlots.entry_for(by_actor, "player:1")
	assert_dict(entry).is_equal(_slots(2, true, 5.0))
	entry[RunSlots.HELD_KEY] = 9

	assert_int(RunSlots.held_for(by_actor, "player:1")).is_equal(2)


# --- TouchKeepLayout -----------------------------------------------------------


func test_layout_centres_are_six_columns_by_two_rows_anchored_top_left() -> void:
	var zero := Vector4.ZERO

	assert_int(TouchKeepLayout.CAPACITY).is_equal(12)
	assert_int(TouchKeepLayout.columns(VIEW, zero)).is_equal(6)
	assert_int(TouchKeepLayout.capacity(VIEW, zero)).is_equal(TouchKeepLayout.CAPACITY)
	assert_vector(TouchKeepLayout.center(0, VIEW, zero)).is_equal(Vector2(92.0, 44.0))
	assert_vector(TouchKeepLayout.center(5, VIEW, zero)).is_equal(Vector2(452.0, 44.0))
	assert_vector(TouchKeepLayout.center(6, VIEW, zero)).is_equal(Vector2(92.0, 116.0))
	assert_vector(TouchKeepLayout.center(11, VIEW, zero)).is_equal(Vector2(452.0, 116.0))
	assert_int(TouchKeepLayout.columns(VIEW, Vector4(80.0, 0.0, 0.0, 0.0))).is_equal(6)
	for index: int in TouchKeepLayout.CAPACITY:
		var at := TouchKeepLayout.center(index, VIEW, zero)
		assert_vector(TouchKeepLayout.center(index, VIEW, Vector4(10.0, 20.0, 0.0, 0.0))).is_equal(
			at
		)
		assert_vector(TouchKeepLayout.center(index, VIEW, Vector4(80.0, 0.0, 0.0, 0.0))).is_equal(
			at + Vector2(24.0, 0.0)
		)


## A side inset costs columns rather than pushing the band into the grid: the
## last column's centre stays a full hit margin left of the grid's first.
func test_layout_columns_drop_under_the_side_insets_so_the_band_never_reaches_the_grid() -> void:
	var clearance := (
		TouchControls.BUTTON_RADIUS_PX
		+ TouchControls.BUTTON_HIT_MARGIN_PX
		+ TouchKeepLayout.RADIUS_PX
	)
	assert_float(clearance).is_equal_approx(114.0, 0.001)
	assert_float(TouchKeepLayout.grid_left_x(VIEW, Vector4.ZERO)).is_equal_approx(600.0, 0.001)
	# [insets, columns, whether the column layout's clearance rule applies, rows of circles]
	var table := [
		[Vector4(0.0, 0.0, 0.0, 0.0), 6, true, TouchKeepLayout.ROWS],
		[Vector4(48.0, 0.0, 0.0, 0.0), 6, true, TouchKeepLayout.ROWS],
		[Vector4(0.0, 0.0, 34.0, 0.0), 6, true, TouchKeepLayout.ROWS],
		[Vector4(0.0, 0.0, 35.0, 0.0), 5, true, TouchKeepLayout.ROWS],
		[Vector4(0.0, 0.0, 48.0, 0.0), 5, true, TouchKeepLayout.ROWS],
		[Vector4(48.0, 0.0, 48.0, 0.0), 5, true, TouchKeepLayout.ROWS],
		[Vector4(80.0, 0.0, 0.0, 0.0), 6, true, TouchKeepLayout.ROWS],
		[Vector4(100.0, 0.0, 0.0, 0.0), 5, true, TouchKeepLayout.ROWS],
		# 852 px of usable width is the phone top row (#1192, #1194): the keep band is one row under
		# the status band, the cluster scale is (852 - 60) / 960 = 0.825 so the stick zone is far
		# below it, and the first circle is at x 92. The row runs to the screen edge (1152 - 300 =
		# 852, vertically clear of the action row), so floor((852 - 36 - 92) / 72) + 1 = 11 fit,
		# and one row is all the capacity. The grid-clearance rule is the column layout's.
		[Vector4(0.0, 0.0, 300.0, 0.0), 11, false, 1],
		# 652 px of usable width: scale (652 - 60) / 960 = 0.617, edge x 652,
		# floor((652 - 36 - 92) / 72) + 1 = 8 circles in the one row.
		[Vector4(0.0, 0.0, 500.0, 0.0), 8, false, 1],
	]
	for case: Array in table:
		var insets: Vector4 = case[0]
		var columns := TouchKeepLayout.columns(VIEW, insets)
		assert_int(columns).override_failure_message(str(insets)).is_equal(int(case[1]))
		assert_int(TouchKeepLayout.capacity(VIEW, insets)).is_equal(columns * int(case[3]))
		if not bool(case[2]):
			continue
		(
			assert_float(TouchKeepLayout.center(columns - 1, VIEW, insets).x)
			. override_failure_message(str(insets))
			. is_less_equal(TouchKeepLayout.grid_left_x(VIEW, insets) - clearance)
		)


func test_layout_entry_at_hits_inside_the_radius_and_misses_outside() -> void:
	var entries: Array[Dictionary] = []
	for index: int in 8:
		entries.append(_skill("skill:%d" % index))
	var radius := TouchKeepLayout.RADIUS_PX
	var diagonal := Vector2(1.0, 1.0).normalized()
	for insets: Vector4 in [Vector4.ZERO, Vector4(0.0, 0.0, 48.0, 0.0)]:
		var first := TouchKeepLayout.center(0, VIEW, insets)
		(
			assert_dict(
				TouchKeepLayout.entry_at(first - Vector2(radius, 0.0), entries, VIEW, insets)
			)
			. is_equal(entries[0])
		)
		(
			assert_dict(
				TouchKeepLayout.entry_at(first - Vector2(radius + 0.5, 0.0), entries, VIEW, insets)
			)
			. is_empty()
		)
		for index: int in entries.size():
			var at := TouchKeepLayout.center(index, VIEW, insets)
			(
				assert_dict(
					TouchKeepLayout.entry_at(at + diagonal * (radius - 0.5), entries, VIEW, insets)
				)
				. is_equal(entries[index])
			)
			(
				assert_dict(
					TouchKeepLayout.entry_at(at + diagonal * (radius + 0.5), entries, VIEW, insets)
				)
				. is_empty()
			)
		(
			assert_dict(TouchKeepLayout.entry_at(Vector2(1000.0, 600.0), entries, VIEW, insets))
			. is_empty()
		)
	assert_int(TouchKeepLayout.columns(VIEW, Vector4(0.0, 0.0, 48.0, 0.0))).is_equal(5)
	assert_vector(TouchKeepLayout.center(5, VIEW, Vector4(0.0, 0.0, 48.0, 0.0))).is_equal(
		Vector2(92.0, 116.0)
	)


func test_layout_labels_cut_names_and_number_the_pressed_ones() -> void:
	var owned := [
		_entry("skill:tide", 5.0, "Tide"),
		_entry("skill:ember", 5.0, "Flame Lash"),
		_entry("skill:gale", 5.0, "Abcdefghijkl"),
	]
	var row := _row(_slots(3, false, 0.0), owned)
	row.toggle_skill("skill:gale")
	row.toggle_skill("skill:tide")
	var cut := TouchKeepLayout.NAME_CHARS

	assert_str(TouchKeepLayout.label(_skill("skill:ember"), row)).is_equal("Flame Lash".left(cut))
	assert_str(TouchKeepLayout.label(_skill("skill:gale"), row)).is_equal(
		TouchKeepLayout.ORDER_LABEL % [1, "Abcdefghijkl".left(cut - 1)]
	)
	assert_str(TouchKeepLayout.label(_skill("skill:tide"), row)).is_equal(
		TouchKeepLayout.ORDER_LABEL % [2, "Tide".left(cut - 1)]
	)
	assert_str(TouchKeepLayout.label(DownedKeepRow.buy_entry(), row)).is_equal(
		TouchKeepLayout.BUY_LABEL
	)


func test_layout_status_and_price_lines_are_empty_unless_shown_or_offered() -> void:
	var owned := _owned(PackedStringArray(["skill:a", "skill:b", "skill:c", "skill:d"]), 30.0)
	var hidden := _row(_slots(1, false, 0.0), owned)
	assert_str(TouchKeepLayout.status_line(hidden)).is_empty()
	assert_str(TouchKeepLayout.price_line(hidden)).is_empty()

	var locked := _row(_slots(2, false, PRICE), owned)
	assert_str(TouchKeepLayout.status_line(locked)).is_equal(locked.status_line())
	assert_str(TouchKeepLayout.price_line(locked)).is_empty()

	var offered := _row(_slots(2, true, PRICE), owned)
	assert_str(TouchKeepLayout.status_line(offered)).is_equal(DownedKeepRow.STATUS_NOTHING)
	assert_str(TouchKeepLayout.price_line(offered)).is_equal(RunSlots.PRICE_LINE % PRICE)


## The panel's label reads the same line for the same state.
func test_layout_text_blocks_for_a_shown_row_with_no_skills_is_keeping_nothing_alone() -> void:
	var font := ThemeDB.fallback_font
	var blocks := TouchKeepLayout.text_blocks(
		font, _row(_slots(2, false, 0.0), []), VIEW, Vector4.ZERO
	)

	assert_int(blocks.size()).is_equal(1)
	assert_str(String(blocks[0]["text"])).is_equal(DownedKeepRow.STATUS_NOTHING)
	var hidden := _row(_slots(1, false, 0.0), [])
	assert_array(TouchKeepLayout.text_blocks(font, hidden, VIEW, Vector4.ZERO)).is_empty()


func test_layout_status_line_for_six_names_of_twelve_characters_is_clipped_to_the_band() -> void:
	var font := ThemeDB.fallback_font
	var size := TouchKeepLayout.TEXT_FONT_SIZE
	var row := _six_twelve_row()
	var raw := row.status_line()
	var band := TouchKeepLayout.text_width(VIEW, Vector4.ZERO)
	assert_int(row.named().size()).is_equal(6)
	assert_float(_width(raw, size)).is_greater(band)

	var blocks := TouchKeepLayout.text_blocks(font, row, VIEW, Vector4.ZERO)

	assert_int(blocks.size()).is_equal(1)
	var text := String(blocks[0]["text"])
	assert_str(text).starts_with("keeping: ")
	assert_str(text).ends_with(TouchKeepLayout.ELLIPSIS)
	assert_float(_width(text, size)).is_less_equal(band)
	assert_float(float(blocks[0]["bottom"]) - float(blocks[0]["top"])).is_equal_approx(
		font.get_height(size), 0.001
	)
	var owned := [_entry("skill:a", 5.0, "Tide"), _entry("skill:b", 5.0, "Ember")]
	var short := _row(_slots(2, false, 0.0), owned)
	short.toggle_skill("skill:a")
	short.toggle_skill("skill:b")
	var short_blocks := TouchKeepLayout.text_blocks(font, short, VIEW, Vector4.ZERO)
	assert_str(String(short_blocks[0]["text"])).is_equal("keeping: Tide, Ember")


func test_layout_price_line_is_clipped_to_the_band_and_keeps_the_number() -> void:
	var font := ThemeDB.fallback_font
	var size := TouchKeepLayout.TEXT_FONT_SIZE
	var band := TouchKeepLayout.text_width(VIEW, Vector4.ZERO)
	var price := 1.0e15
	assert_float(_width(RunSlots.PRICE_LINE % price, size)).is_greater(band)

	var blocks := TouchKeepLayout.text_blocks(font, _buy_row(price), VIEW, Vector4.ZERO)

	assert_int(blocks.size()).is_equal(2)
	var text := String(blocks[1]["text"])
	assert_str(text).starts_with("One more costs ")
	assert_str(text).contains("%.0f" % price)
	assert_str(text).ends_with(TouchKeepLayout.ELLIPSIS)
	assert_float(_width(text, size)).is_less_equal(band)
	var short := TouchKeepLayout.text_blocks(font, _buy_row(PRICE), VIEW, Vector4.ZERO)
	assert_int(short.size()).is_equal(2)
	assert_str(String(short[1]["text"])).is_equal(RunSlots.PRICE_LINE % PRICE)


func test_layout_text_is_top_fixed_follows_the_left_inset_and_stops_before_the_grid() -> void:
	var font := ThemeDB.fallback_font
	for row: DownedKeepRow in [_six_twelve_row(), _buy_row(1.0e15)]:
		var reference := TouchKeepLayout.text_blocks(font, row, VIEW, Vector4.ZERO)
		assert_bool(reference.is_empty()).is_false()
		for top: float in [0.0, 20.0, 32.0]:
			var blocks := TouchKeepLayout.text_blocks(font, row, VIEW, Vector4(0.0, top, 0.0, 0.0))
			for index: int in blocks.size():
				assert_float(float(blocks[index]["top"])).is_equal(float(reference[index]["top"]))
				assert_float(float(blocks[index]["bottom"])).is_equal(
					float(reference[index]["bottom"])
				)
		for block: Dictionary in TouchKeepLayout.text_blocks(
			font, row, VIEW, Vector4(100.0, 0.0, 0.0, 0.0)
		):
			assert_float(float(block["left"])).is_equal_approx(100.0, 0.001)
			assert_float(float(block["right"])).is_less_equal(520.0)
		for right: float in [0.0, 48.0]:
			var insets := Vector4(0.0, 0.0, right, 0.0)
			var grid_hit_edge := (
				TouchKeepLayout.grid_left_x(VIEW, insets)
				- TouchControls.BUTTON_RADIUS_PX
				- TouchControls.BUTTON_HIT_MARGIN_PX
			)
			for block: Dictionary in TouchKeepLayout.text_blocks(font, row, VIEW, insets):
				assert_float(float(block["right"])).is_less_equal(grid_hit_edge)
				assert_float(float(block["right"])).is_less_equal(520.0)


func test_layout_fit_clips_with_an_ellipsis_and_never_exceeds_the_width() -> void:
	var font := ThemeDB.fallback_font
	var size := TouchKeepLayout.TEXT_FONT_SIZE
	var long := DownedKeepRow.STATUS_LINE % ", ".join(PackedStringArray(TWELVE_CHAR_NAMES))
	var ellipsis := _width(TouchKeepLayout.ELLIPSIS, size)
	assert_float(ellipsis).is_greater(0.0)

	assert_str(TouchKeepLayout.fit(font, "Tide", size, 100.0)).is_equal("Tide")
	var fitted := TouchKeepLayout.fit(font, long, size, 100.0)
	assert_str(fitted).ends_with(TouchKeepLayout.ELLIPSIS)
	assert_float(_width(fitted, size)).is_less_equal(100.0)
	assert_str(TouchKeepLayout.fit(font, long, size, ellipsis)).is_equal(TouchKeepLayout.ELLIPSIS)
	assert_str(TouchKeepLayout.fit(font, long, size, ellipsis - 0.5)).is_empty()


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


## Every entry carries a name that differs from its id, so a status line or a
## label that fell back to the id could not pass a case by accident.
func _entry(skill_id: String, proficiency: float, skill_name := "") -> Dictionary:
	var named := skill_name if not skill_name.is_empty() else _derived_name(skill_id)
	return {"actor": "player:1", "id": skill_id, "name": named, "proficiency": proficiency}


func _derived_name(skill_id: String) -> String:
	return skill_id.trim_prefix("skill:").capitalize()


func _slots(held: int, unlocked: bool, price: float) -> Dictionary:
	return {
		RunSlots.HELD_KEY: held, RunSlots.UNLOCKED_KEY: unlocked, RunSlots.NEXT_PRICE_KEY: price
	}


func _row(slots: Dictionary, owned: Array) -> DownedKeepRow:
	var row := DownedKeepRow.new()
	row.sync(slots, owned)
	return row


func _skill(skill_id: String) -> Dictionary:
	return DownedKeepRow.skill_entry(skill_id)


func _six_twelve_row() -> DownedKeepRow:
	var owned: Array = []
	for index: int in TWELVE_CHAR_NAMES.size():
		owned.append(_entry("skill:%d" % index, 10.0, String(TWELVE_CHAR_NAMES[index])))
	var row := _row(_slots(6, false, 0.0), owned)
	for index: int in TWELVE_CHAR_NAMES.size():
		row.toggle_skill("skill:%d" % index)
	return row


## A held-2 body offered a buy at `price`, holding four skills of `price` each,
## with the buy on and three of them named.
func _buy_row(price: float) -> DownedKeepRow:
	var owned: Array = []
	for skill_id: String in ["skill:tide", "skill:ember", "skill:gale", "skill:moss"]:
		owned.append(_entry(skill_id, price))
	var row := _row(_slots(2, true, price), owned)
	row.toggle_buy()
	for skill_id: String in ["skill:tide", "skill:ember", "skill:gale"]:
		row.toggle_skill(skill_id)
	return row


func _width(text: String, font_size: int) -> float:
	return ThemeDB.fallback_font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size).x
