extends GdUnitTestSuite

## The turn strip (D-GROUP): the beat's due actions as a screen element, a horde
## as one row with a count. It reads archetype and count and nothing else — no
## HP, will, speed or tick can reach it through `pending_strip_entries`.

var _arena: Arena
var _player: PlayerActor
var _strip: TurnStrip


func before_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.turn_controller.enabled = true
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	_strip = auto_free(TurnStrip.new())
	_strip.arena = _arena
	_strip.player = _player
	add_child(_strip)


func after_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


func test_strip_entries_are_archetype_and_count_only() -> void:
	_hostile_group("husk", 3, Vector2(40.0, 0.0))
	_arena.turn_controller.begin_battle(_player)

	var entries := _arena.turn_controller.pending_strip_entries(_player)

	assert_int(entries.size()).is_equal(1)
	var keys := entries[0].keys()
	keys.sort()
	assert_array(keys).is_equal(
		[TurnBasedCombat.STRIP_ARCHETYPE_KEY, TurnBasedCombat.STRIP_COUNT_KEY]
	)


func test_strip_matches_the_current_beats_groups() -> void:
	_hostile_group("husk", 12, Vector2(40.0, 0.0))
	_hostile_group("choirmaster", 1, Vector2(40.0, 0.0))
	_arena.turn_controller.begin_battle(_player)

	_strip._process(0.0)

	assert_bool(_strip.visible).is_true()
	assert_array(_strip.rows()).contains_exactly_in_any_order(["×12 Husks", "×1 Choirmaster"])


## The count is who will strike this beat, not who shares the clock entry: a
## member out of strike range is left out, so the row agrees with the incoming
## strike count the battle panel shows.
func test_strip_excludes_an_out_of_range_member_from_its_count() -> void:
	_hostile_group("husk", 11, Vector2(40.0, 0.0))
	_hostile_group("husk", 1, Vector2(180.0, 0.0))
	_arena.turn_controller.begin_battle(_player)

	_strip._process(0.0)

	assert_int(_arena.turn_controller.pending_attack_count(_player)).is_equal(11)
	assert_array(_strip.rows()).is_equal(["×11 Husks"])


## A group with no member in strike range shows no incoming count — no "×0" row —
## while an in-range group beside it still shows.
func test_strip_omits_a_group_with_no_member_in_range() -> void:
	_hostile_group("husk", 3, Vector2(40.0, 0.0))
	_hostile_group("choirmaster", 2, Vector2(180.0, 0.0))
	_arena.turn_controller.begin_battle(_player)

	_strip._process(0.0)

	assert_int(_arena.turn_controller.pending_attack_count(_player)).is_equal(3)
	(
		assert_array(_arena.turn_controller.pending_strip_entries(_player))
		. is_equal(
			[
				{
					TurnBasedCombat.STRIP_ARCHETYPE_KEY: "husk",
					TurnBasedCombat.STRIP_COUNT_KEY: 3,
				}
			]
		)
	)
	assert_array(_strip.rows()).is_equal(["×3 Husks"])


## Every due member out of range: no entries at all, and the panel is hidden.
func test_strip_shows_no_rows_when_no_member_is_in_range() -> void:
	_hostile_group("husk", 4, Vector2(180.0, 0.0))
	_arena.turn_controller.begin_battle(_player)

	_strip._process(0.0)

	assert_int(_arena.turn_controller.pending_attack_count(_player)).is_equal(0)
	assert_array(_arena.turn_controller.pending_strip_entries(_player)).is_empty()
	assert_array(_strip.rows()).is_empty()


## Each decision prepares a new beat, and the strip reads that beat rather than
## the one it first saw: a fallen member leaves the count, an arrival adds a row.
func test_strip_updates_on_every_decision() -> void:
	var trio := _hostile_group("husk", 3, Vector2(40.0, 0.0))
	_arena.turn_controller.begin_battle(_player)
	_strip._process(0.0)
	assert_array(_strip.rows()).is_equal(["×3 Husks"])

	trio[0].hp = 0.0
	_player.verb_controller.resolve("dodge", {})
	_strip._process(0.0)
	assert_array(_strip.rows()).is_equal(["×2 Husks"])

	_hostile_group("choirmaster", 1, Vector2(40.0, 0.0))
	_player.verb_controller.resolve("block", {})
	_strip._process(0.0)
	assert_array(_strip.rows()).contains_exactly_in_any_order(["×2 Husks", "×1 Choirmaster"])


func test_strip_hidden_outside_combat() -> void:
	var far: EnemySquare = _hostile_group("husk", 1, Vector2(5000.0, 0.0))[0]

	_strip._process(0.0)
	assert_bool(_strip.visible).is_false()

	far.global_position = Vector2(40.0, 0.0)
	_arena.turn_controller.begin_battle(_player)
	_strip._process(0.0)
	assert_bool(_strip.visible).is_true()


## A hostile with no floor-document kind is named for what it is, never "NPC",
## which this codebase keeps for non-hostile personas.
func test_strip_names_a_hostile_without_an_archetype_as_hostile() -> void:
	_hostile_group("", 2, Vector2(40.0, 0.0))
	_arena.turn_controller.begin_battle(_player)

	_strip._process(0.0)

	assert_array(_strip.rows()).is_equal(["×2 Hostiles"])


## #635: an idle-protected body is counted on a line of its own under the rows,
## never as a row, so the rows stay what `pending_strip_entries` says.
func test_the_strip_counts_absent_bodies_in_its_away_line() -> void:
	var other: PlayerActor = auto_free(TestSupport.make_player("player:away"))
	_arena.actors.add_child(other, true)
	other.global_position = Vector2(0.0, 40.0)
	other.turn_idle_protected = true
	_hostile_group("husk", 1, Vector2(40.0, 0.0))
	_arena.turn_controller.begin_battle(_player)

	_strip._process(0.0)

	assert_str(_strip.away_text()).is_equal("×1 away")
	assert_array(_strip.rows()).is_equal(["×1 Husk"])


func test_a_protected_player_sees_a_fixed_message_on_its_own_strip_with_no_fight() -> void:
	_player.turn_idle_protected = true

	_strip._process(0.0)

	assert_bool(_strip.visible).is_true()
	assert_bool(_strip._panel.visible).is_true()
	assert_array(_strip.rows()).is_empty()
	assert_str(_strip.away_text()).is_equal("Away — act to rejoin")


## #672: a body held for a level-up pick is choosing, not away, on its own strip;
## every other body still counts it as away.
func test_a_body_held_for_a_pick_sees_it_is_choosing_and_the_others_count_it_away() -> void:
	var other: PlayerActor = auto_free(TestSupport.make_player("player:other"))
	_arena.actors.add_child(other, true)
	other.global_position = Vector2(0.0, 40.0)
	_hostile_group("husk", 1, Vector2(40.0, 0.0))
	_arena.turn_controller.begin_battle(other)
	TestSupport.owe_level_up(_arena, _player)
	_player.turn_idle_protected = true

	_strip._process(0.0)

	assert_bool(_strip.visible).is_true()
	assert_str(_strip.away_text()).is_equal(TurnStrip.CHOOSING_SELF_TEXT)
	assert_str(_strip.away_text()).is_equal("Choosing — the party goes on")
	_strip.player = other
	assert_str(_strip.away_text()).is_equal("×1 away")

	_strip.player = _player
	TestSupport.owe_level_up(_arena, _player, 0)
	assert_str(_strip.away_text()).is_equal(TurnStrip.AWAY_SELF_TEXT)


func test_rows_and_pending_strip_entries_are_unchanged_when_nobody_is_away() -> void:
	_hostile_group("husk", 3, Vector2(40.0, 0.0))
	_arena.turn_controller.begin_battle(_player)

	_strip._process(0.0)

	assert_str(_strip.away_text()).is_empty()
	assert_array(_strip.rows()).is_equal(["×3 Husks"])
	assert_array(_arena.turn_controller.pending_strip_entries(_player)).is_equal(
		[{TurnBasedCombat.STRIP_ARCHETYPE_KEY: "husk", TurnBasedCombat.STRIP_COUNT_KEY: 3}]
	)


func _hostile_group(archetype: String, count: int, at: Vector2) -> Array[EnemySquare]:
	var members := TestSupport.add_hostile_group(_arena, archetype, 1.0, count, at)
	for member: EnemySquare in members:
		auto_free(member)
	return members
