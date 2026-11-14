extends GdUnitTestSuite

## `ArmedHand`'s rules over a bare dictionary (RFC 0016 B1, proposal D-ARMED and
## D-ARMCAP, not yet in ARCHITECTURE.md): which held skills a body has armed, in
## what order, and how a grant, a prune and a spawn change that list. No scene:
## every rule takes the dictionary it reads or writes, as `RunSlots` does.

const ACTOR := "player:hand"
const A := "skill:a"
const B := "skill:b"
const C := "skill:c"
const D := "skill:d"
const E := "skill:e"
const X := "skill:x"


func _held(ids: Array) -> Array:
	var held: Array = []
	for skill_id: String in ids:
		held.append(TestSupport.make_skill({"id": skill_id}))
	return held


func _ids(entries: Array) -> Array:
	var ids: Array = []
	for entry: Dictionary in entries:
		ids.append(str(entry["id"]))
	return ids


## The whole-list rules (`refusal`, `replace`): a valid request is stored in the order given,
## and every refusal names its reason and changes nothing.
func test_replace_stores_a_valid_reordered_subset() -> void:
	var by_actor := {ACTOR: [A, B]}
	var reason := ArmedHand.replace(by_actor, ACTOR, _held([A, B, C]), 1, [B, A])
	assert_str(reason).is_empty()
	assert_array(by_actor[ACTOR]).is_equal([B, A])


func test_replace_with_an_empty_list_disarms_all() -> void:
	var by_actor := {ACTOR: [A, B]}
	assert_str(ArmedHand.replace(by_actor, ACTOR, _held([A, B]), 1, [])).is_empty()
	assert_array(by_actor[ACTOR]).is_empty()


func test_refusals_name_their_reason_and_change_nothing() -> void:
	var held := _held([A, B, C])
	var by_actor := {ACTOR: [A]}
	assert_str(ArmedHand.refusal({}, ACTOR, held, 1, [A])).is_equal(ArmedHand.REFUSE_NO_HAND)
	assert_str(ArmedHand.refusal(by_actor, ACTOR, held, 1, [A, B, C])).is_equal(
		ArmedHand.REFUSE_OVER_CAP
	)
	assert_str(ArmedHand.refusal(by_actor, ACTOR, held, 1, [X])).is_equal(ArmedHand.REFUSE_NOT_HELD)
	assert_str(ArmedHand.refusal(by_actor, ACTOR, held, 1, [A, A])).is_equal(
		ArmedHand.REFUSE_DUPLICATE
	)
	assert_str(ArmedHand.replace(by_actor, ACTOR, held, 1, [X])).is_equal(ArmedHand.REFUSE_NOT_HELD)
	assert_array(by_actor[ACTOR]).is_equal([A])


func test_the_cap_boundary_follows_armed_cap_at_levels_five_and_six() -> void:
	var held := _held([A, B, C, D, E, X])
	var by_actor := {ACTOR: []}
	assert_str(ArmedHand.refusal(by_actor, ACTOR, held, 5, [A, B])).is_empty()
	assert_str(ArmedHand.refusal(by_actor, ACTOR, held, 5, [A, B, C])).is_equal(
		ArmedHand.REFUSE_OVER_CAP
	)
	assert_str(ArmedHand.refusal(by_actor, ACTOR, held, 6, [A, B, C])).is_empty()


func test_the_stored_list_is_never_aliased_to_the_input() -> void:
	var by_actor := {ACTOR: []}
	var requested := [A]
	ArmedHand.replace(by_actor, ACTOR, _held([A]), 1, requested)
	requested.append(B)
	assert_array(by_actor[ACTOR]).is_equal([A])


## A hand formed empty, then granted `ids` one by one at `level`, each held list
## growing as the ledger's would. Returns what each grant answered.
func _grant_each(by_actor: Dictionary, ids: Array, level: int) -> Array:
	var answers: Array = []
	var held_ids: Array = []
	for skill_id: String in ids:
		held_ids.append(skill_id)
		answers.append(ArmedHand.arm_on_grant(by_actor, ACTOR, _held(held_ids), skill_id, level))
	return answers


# --- arm_on_grant ------------------------------------------------------------


## The cap is `ArmedCap.for_level`: 2 at levels 1 and 5, 3 at 6 and 10, 4 at 11.
## A grant at the cap is held unarmed and the list is unchanged.
func test_a_grant_arms_while_the_hand_is_under_the_cap() -> void:
	for row: Array in [[1, 2], [5, 2], [6, 3], [10, 3], [11, 4]]:
		var level: int = row[0]
		var cap: int = row[1]
		var by_actor := {ACTOR: []}
		var ids: Array = [A, B, C, D, E].slice(0, cap + 1)
		var answers := _grant_each(by_actor, ids, level)
		(
			assert_array(ArmedHand.ids_for(by_actor, ACTOR))
			. override_failure_message("level %d should arm %d" % [level, cap])
			. is_equal(ids.slice(0, cap))
		)
		assert_bool(bool(answers[cap])).is_false()


func test_a_grant_never_duplicates_an_armed_id() -> void:
	var by_actor := {ACTOR: [A]}

	assert_bool(ArmedHand.arm_on_grant(by_actor, ACTOR, _held([A]), A, 1)).is_false()
	assert_array(ArmedHand.ids_for(by_actor, ACTOR)).is_equal([A])


func test_a_grant_to_a_body_with_no_hand_creates_nothing() -> void:
	var by_actor := {}

	var changed := ArmedHand.arm_on_grant(by_actor, FloorSpawner.BOSS_ACTOR_ID, _held([A]), A, 1)

	assert_bool(changed).is_false()
	assert_bool(ArmedHand.has_hand(by_actor, FloorSpawner.BOSS_ACTOR_ID)).is_false()
	assert_dict(by_actor).is_empty()


## Prune runs before the cap check, so an id trimmed away with no signal never
## holds room a new grant needs.
func test_a_stale_id_is_pruned_before_the_cap_is_read() -> void:
	var by_actor := {ACTOR: [A, B]}

	var changed := ArmedHand.arm_on_grant(by_actor, ACTOR, _held([A, C]), C, 1)

	assert_bool(changed).is_true()
	assert_array(ArmedHand.ids_for(by_actor, ACTOR)).is_equal([A, C])


## A trimmed id that is granted again reads as held, so it keeps its old place.
func test_a_regranted_id_keeps_its_old_place() -> void:
	var by_actor := {ACTOR: [A, B]}

	var changed := ArmedHand.arm_on_grant(by_actor, ACTOR, _held([A, B]), B, 1)

	assert_bool(changed).is_false()
	assert_array(ArmedHand.ids_for(by_actor, ACTOR)).is_equal([A, B])


## The prune changed the list even though the granted id was already armed.
func test_a_prune_alone_reports_a_change() -> void:
	var by_actor := {ACTOR: [A, X, B]}

	var changed := ArmedHand.arm_on_grant(by_actor, ACTOR, _held([A, B]), B, 1)

	assert_bool(changed).is_true()
	assert_array(ArmedHand.ids_for(by_actor, ACTOR)).is_equal([A, B])


## Room freed by a prune is not filled from skills already held; only a new grant arms.
func test_freed_room_never_rearms_an_old_held_skill() -> void:
	var by_actor := {ACTOR: []}
	_grant_each(by_actor, [A, B, C], 1)
	assert_array(ArmedHand.ids_for(by_actor, ACTOR)).is_equal([A, B])

	assert_bool(ArmedHand.prune(by_actor, ACTOR, _held([B, C]))).is_true()

	assert_array(ArmedHand.ids_for(by_actor, ACTOR)).is_equal([B])
	assert_bool(ArmedHand.is_armed(by_actor, ACTOR, C)).is_false()


# --- prune -------------------------------------------------------------------


func test_prune_keeps_the_order_of_what_is_still_held() -> void:
	var by_actor := {ACTOR: [C, A, B]}

	assert_bool(ArmedHand.prune(by_actor, ACTOR, _held([A, B, C]))).is_false()
	assert_bool(ArmedHand.prune(by_actor, ACTOR, _held([B, C]))).is_true()

	assert_array(ArmedHand.ids_for(by_actor, ACTOR)).is_equal([C, B])


func test_prune_of_a_body_with_no_hand_creates_nothing() -> void:
	var by_actor := {}

	assert_bool(ArmedHand.prune(by_actor, ACTOR, _held([A]))).is_false()
	assert_dict(by_actor).is_empty()


# --- seed_carried ------------------------------------------------------------


func test_seed_arms_the_first_cap_held_skills_in_ledger_order() -> void:
	var by_actor := {}

	assert_bool(ArmedHand.seed_carried(by_actor, ACTOR, _held([C, A, B]), 1)).is_true()

	assert_array(ArmedHand.ids_for(by_actor, ACTOR)).is_equal([C, A])


func test_seed_forms_a_hand_once() -> void:
	var by_actor := {}
	ArmedHand.seed_carried(by_actor, ACTOR, _held([A]), 1)

	assert_bool(ArmedHand.seed_carried(by_actor, ACTOR, _held([B, C]), 6)).is_false()

	assert_array(ArmedHand.ids_for(by_actor, ACTOR)).is_equal([A])


func test_seed_of_a_body_holding_nothing_gives_an_empty_hand() -> void:
	var by_actor := {}

	assert_bool(ArmedHand.seed_carried(by_actor, ACTOR, [], 1)).is_true()

	assert_bool(ArmedHand.has_hand(by_actor, ACTOR)).is_true()
	assert_array(ArmedHand.ids_for(by_actor, ACTOR)).is_empty()


# --- reads -------------------------------------------------------------------


func test_ids_for_is_a_copy() -> void:
	var by_actor := {ACTOR: [A]}

	var ids := ArmedHand.ids_for(by_actor, ACTOR)
	ids.append(B)

	assert_array(by_actor[ACTOR]).is_equal([A])
	assert_array(ArmedHand.ids_for(by_actor, "player:other")).is_empty()


func test_forget_removes_the_entry() -> void:
	var by_actor := {ACTOR: [A]}

	ArmedHand.forget(by_actor, ACTOR)

	assert_bool(ArmedHand.has_hand(by_actor, ACTOR)).is_false()


func test_ordered_follows_the_armed_order() -> void:
	var held := _held([A, B, C])

	assert_array(_ids(ArmedHand.ordered(held, [C, A]))).is_equal([C, A])


func test_ordered_skips_armed_ids_that_are_not_held() -> void:
	var held := _held([A, B])

	assert_array(_ids(ArmedHand.ordered(held, [X, B, A]))).is_equal([B, A])


func test_ordered_with_no_armed_list_returns_every_held_skill() -> void:
	var held := _held([A, B, C])

	assert_array(_ids(ArmedHand.ordered(held, null))).is_equal([A, B, C])
	assert_array(ArmedHand.ordered(held, [])).is_empty()


## A body outside any arena has no run to hold a hand, so it fires every held skill.
func test_fireable_outside_an_arena_is_every_held_skill() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player(ACTOR))
	var held := _held([A, B, C])

	assert_that(ArmedHand.armed_ids_for(player)).is_null()
	assert_array(_ids(ArmedHand.fireable(player, held))).is_equal([A, B, C])
	assert_array(ArmedHand.fireable(player, [])).is_empty()
