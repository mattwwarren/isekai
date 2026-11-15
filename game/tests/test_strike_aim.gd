extends GdUnitTestSuite

# #1044: a strike's default aim prefers the nearest hostile in reach and falls
# back to the nearest non-hostile body. Social verbs keep their nearest-body
# query. There is no explicit pick (that is #1049).

var _arena: Arena
var _player: PlayerActor
var _menu: BattleActionMenu


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.run_seed = 1
	_arena.turn_controller.enabled = true
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func _hostile_at(gap: float) -> EnemySquare:
	var enemy := auto_free(TestSupport.make_enemy("enemy:hostile")) as EnemySquare
	enemy.archetype = "husk"
	_arena.actors.add_child(enemy, true)
	enemy.set_physics_process(false)
	TestSupport.place_at_edge_gap(enemy, _player, gap)
	return enemy


func _neutral_at(gap: float) -> NPCSquare:
	var npc := TestSupport.add_npc_to_arena(
		_arena, "npc:mara", Vector2.ZERO, TestSupport.make_persona("persona:mara", "Mara")
	)
	auto_free(npc)
	npc.set_physics_process(false)
	TestSupport.place_at_edge_gap(npc, _player, gap)
	return npc


func _friendly_at(gap: float, state := "") -> NPCSquare:
	var npc := _neutral_at(gap)
	npc.disposition = 0.8
	if state != "":
		npc.will_break_state = state
	return npc


func test_a_neutral_nearer_than_a_hostile_is_not_aimed() -> void:
	var hostile := _hostile_at(40.0)
	var neutral := _neutral_at(10.0)
	assert_object(_player.aimed_target_for_verb("strike")).is_same(hostile)
	assert_object(_player._aimed_target_path("strike")).is_equal(hostile.get_path())
	_player.request_battle_action("strike")
	assert_float(hostile.hp).is_less(hostile.hp_max)
	assert_float(neutral.hp).is_equal(neutral.hp_max)


func test_with_no_hostile_in_range_the_neutral_is_aimed() -> void:
	_hostile_at(200.0)
	var neutral := _neutral_at(10.0)
	assert_object(_player.aimed_target_for_verb("strike")).is_same(neutral)
	assert_object(_player._aimed_target_path("strike")).is_equal(neutral.get_path())


func test_a_friendly_or_followed_body_is_neutral_for_aim() -> void:
	var hostile := _hostile_at(40.0)
	var friendly := _friendly_at(10.0)
	assert_object(_player.aimed_target_for_verb("strike")).is_same(hostile)
	friendly.hp = 0
	assert_object(_player.aimed_target_for_verb("strike")).is_same(hostile)
	hostile.hp = 0
	var follower := _friendly_at(10.0, SocialParams.FOLLOW_STATE)
	assert_object(_player.aimed_target_for_verb("strike")).is_same(follower)


func test_another_player_is_never_aimed() -> void:
	var other := (
		auto_free(TestSupport.add_player_to_arena(self, _arena, "player:other")) as PlayerActor
	)
	TestSupport.place_at_edge_gap(other, _player, 10.0)
	assert_object(_player.aimed_target_for_verb("strike")).is_null()
	var hostile := _hostile_at(40.0)
	assert_object(_player.aimed_target_for_verb("strike")).is_same(hostile)


func test_social_verbs_keep_their_own_target_query() -> void:
	_hostile_at(40.0)
	var neutral := _neutral_at(10.0)
	assert_object(_player.aimed_target_for_verb("persuade")).is_same(neutral)
	assert_object(_player._aimed_target_path("persuade")).is_equal(neutral.get_path())


func test_aim_has_no_memory_between_reads() -> void:
	var hostile := _hostile_at(40.0)
	var neutral := _neutral_at(10.0)
	assert_object(_player.aimed_target_for_verb("strike")).is_same(hostile)
	TestSupport.place_at_edge_gap(hostile, _player, 500.0)
	assert_object(_player.aimed_target_for_verb("strike")).is_same(neutral)
	TestSupport.place_at_edge_gap(hostile, _player, 40.0)
	assert_object(_player.aimed_target_for_verb("strike")).is_same(hostile)
	assert_object(_player.aimed_target_for_verb("strike")).is_same(hostile)


func test_a_dead_hostile_no_longer_wins() -> void:
	var hostile := _hostile_at(40.0)
	var neutral := _neutral_at(10.0)
	hostile.hp = 0
	assert_object(_player.aimed_target_for_verb("strike")).is_same(neutral)


func test_display_name_prefers_persona_name_then_archetype_then_actor_id() -> void:
	var npc := _neutral_at(10.0)
	assert_str(StrikeAim.display_name(npc)).is_equal("Mara")
	var square := auto_free(TestSupport.make_enemy("enemy:bare")) as EnemySquare
	square.archetype = "husk"
	assert_str(StrikeAim.display_name(square)).is_equal("Husk")
	var bare := auto_free(TestSupport.make_enemy("enemy:bare2")) as EnemySquare
	bare.archetype = ""
	bare.persona_name = ""
	assert_str(StrikeAim.display_name(bare)).is_equal("Enemy")


func test_status_name_tags_a_neutral() -> void:
	var hostile := _hostile_at(40.0)
	var neutral := _neutral_at(10.0)
	assert_str(StrikeAim.status_name(_player, neutral)).is_equal("Mara (neutral)")
	assert_bool(StrikeAim.is_hostile(_player, hostile)).is_true()
	assert_bool(StrikeAim.is_hostile(_player, neutral)).is_false()


func _menu_for_player() -> BattleActionMenu:
	_menu = auto_free(TestSupport.make_battle_menu(_arena, _player)) as BattleActionMenu
	add_child(_menu)
	_arena.turn_controller.begin_battle(_player)
	_menu._process(0.0)
	return _menu


func test_status_line_names_a_hostile_aim_without_a_tag() -> void:
	_hostile_at(40.0)
	_neutral_at(10.0)
	var menu := _menu_for_player()
	assert_str(menu._status.text).contains("target: Husk")
	assert_str(menu._status.text).not_contains("(neutral)")


func test_status_line_tags_a_neutral_aim() -> void:
	_hostile_at(200.0)
	_neutral_at(10.0)
	var menu := _menu_for_player()
	assert_str(menu._status.text).contains("target: Mara (neutral)")


func test_status_line_says_none_when_nothing_is_in_reach() -> void:
	# In battle-start range (so the fight starts) but beyond strike reach.
	_hostile_at(200.0)
	var menu := _menu_for_player()
	assert_str(menu._status.text).contains("target: none")


## #1080 (A3): a hyphenated archetype reads as words on the battle bar, and no
## slug or actor id reaches it.
func test_a_hyphenated_archetype_reads_as_words_in_the_status_line() -> void:
	var hostile := _hostile_at(40.0)
	hostile.archetype = "kennel-hound"
	var menu := _menu_for_player()
	assert_str(menu._status.text).contains("target: Kennel Hound")
	assert_str(menu._status.text).not_contains("kennel")
	assert_str(menu._status.text).not_contains("-")
