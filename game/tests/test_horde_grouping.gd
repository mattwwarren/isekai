extends GdUnitTestSuite

## D-GROUP on its own: which due entries fold into one horde action. A group is
## hostiles of one archetype and speed band due at the same tick; the fold reads
## nothing else, so no fight is started here. The arena is only a container
## `TestSupport.add_hostile_group` can spawn into — its turn controller stays
## disabled.

var _arena: Arena


func before_test() -> void:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_group_key_combines_archetype_and_speed_band() -> void:
	var first := _loose("husk", 1.0)
	var second := _loose("husk", 1.0)
	var other_kind := _loose("choirmaster", 1.0)
	var other_band := _loose("husk", 2.0)

	assert_str(HordeGrouping.group_key(first)).is_equal(HordeGrouping.group_key(second))
	assert_str(HordeGrouping.group_key(other_kind)).is_not_equal(HordeGrouping.group_key(first))
	assert_str(HordeGrouping.group_key(other_band)).is_not_equal(HordeGrouping.group_key(first))


func test_fold_collapses_same_key_same_tick_entries_into_one_group() -> void:
	var members := _group("husk", 1.0, 12)

	var groups := HordeGrouping.fold(_entries(members, [0]))

	assert_int(groups.size()).is_equal(1)
	assert_int(groups[0].count()).is_equal(12)
	assert_str(groups[0].archetype).is_equal("husk")


func test_fold_keeps_a_different_archetype_or_band_as_its_own_entry() -> void:
	var fodder := _group("husk", 1.0, 12)
	var other := _group("choirmaster", 1.0, 1)

	var groups := HordeGrouping.fold(_entries(fodder + other, [0]))

	assert_int(groups.size()).is_equal(2)
	assert_int(groups[0].count()).is_equal(12)
	assert_int(groups[1].count()).is_equal(1)
	assert_str(groups[1].archetype).is_equal("choirmaster")


## A speed-2.0 pair is due twice in one beat. Each repeat is its own action of
## two, never one action of four nor four actions of one.
func test_fold_gives_two_actions_when_the_same_key_is_due_at_two_different_ticks() -> void:
	var pair := _group("husk", 2.0, 2)

	var groups := HordeGrouping.fold(_entries(pair, [0, 350]))

	assert_int(groups.size()).is_equal(2)
	for group: HordeGroupAction in groups:
		assert_int(group.count()).is_equal(2)


## The fold keeps the clock's order: a group sits where its first member was
## due, whatever sort another key would give.
func test_fold_preserves_clock_order_of_first_appearance() -> void:
	var zeta := _group("zeta", 1.0, 2)
	var alpha := _group("alpha", 1.0, 2)
	var due: Array = [
		[0, 0, zeta[0].actor_id, zeta[0]],
		[0, 1, alpha[0].actor_id, alpha[0]],
		[0, 2, zeta[1].actor_id, zeta[1]],
		[0, 3, alpha[1].actor_id, alpha[1]],
	]

	var groups := HordeGrouping.fold(due)

	assert_int(groups.size()).is_equal(2)
	assert_str(groups[0].archetype).is_equal("zeta")
	assert_str(groups[1].archetype).is_equal("alpha")
	assert_int(groups[0].count()).is_equal(2)
	assert_int(groups[1].count()).is_equal(2)


## `TimelineClock`'s due tuple is `[at, tie key, actor id, body]`; the fold
## reads only the tick and the body, so the tie-key slot is left at zero.
func _entries(members: Array, ticks: Array) -> Array:
	var due: Array = []
	for at: int in ticks:
		for member: EnemySquare in members:
			due.append([at, 0, member.actor_id, member])
	return due


func _group(archetype: String, speed: float, count: int) -> Array[EnemySquare]:
	var members := TestSupport.add_hostile_group(_arena, archetype, speed, count, Vector2.ZERO)
	for member: EnemySquare in members:
		auto_free(member)
	return members


func _loose(archetype: String, speed: float) -> EnemySquare:
	return _group(archetype, speed, 1)[0]
