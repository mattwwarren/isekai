extends GdUnitTestSuite

# #1044: the local player's strike target gets a world ring, coloured hostile or
# neutral. Local-only, never on remote mirrors.

var _net: NetLoopback
var _arena: Arena
var _player: PlayerActor
var _hostile: EnemySquare
var _neutral: NPCSquare
var _marker: StrikeTargetMarker


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	_hostile = auto_free(TestSupport.make_enemy("enemy:hostile")) as EnemySquare
	_arena.actors.add_child(_hostile, true)
	_hostile.set_physics_process(false)
	_neutral = TestSupport.add_npc_to_arena(
		_arena, "npc:mara", Vector2.ZERO, TestSupport.make_persona("persona:mara", "Mara")
	)
	auto_free(_neutral)
	_neutral.set_physics_process(false)
	_marker = StrikeTargetMarker.new()
	_marker.owner_player = _player
	_player.add_child(_marker)


func after_test() -> void:
	if _net != null:
		_net.teardown()
		_net = null
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_the_aimed_hostile_is_marked_in_the_hostile_colour() -> void:
	TestSupport.place_at_edge_gap(_neutral, _player, 10.0)
	TestSupport.place_at_edge_gap(_hostile, _player, 40.0)
	assert_object(_marker.current_target()).is_same(_hostile)
	assert_bool((_marker.marker_color()) == StrikeTargetMarker.HOSTILE_COLOR).is_true()


func test_a_lone_neutral_in_reach_is_marked_in_the_neutral_colour() -> void:
	TestSupport.place_at_edge_gap(_neutral, _player, 10.0)
	TestSupport.place_at_edge_gap(_hostile, _player, 400.0)
	assert_object(_marker.current_target()).is_same(_neutral)
	assert_bool((_marker.marker_color()) == StrikeTargetMarker.NEUTRAL_COLOR).is_true()
	assert_bool(StrikeTargetMarker.HOSTILE_COLOR == StrikeTargetMarker.NEUTRAL_COLOR).is_false()


func test_nothing_in_reach_marks_nothing() -> void:
	TestSupport.place_at_edge_gap(_neutral, _player, 400.0)
	TestSupport.place_at_edge_gap(_hostile, _player, 400.0)
	assert_object(_marker.current_target()).is_null()


func test_the_mark_follows_the_aim_when_the_hostile_dies() -> void:
	TestSupport.place_at_edge_gap(_neutral, _player, 10.0)
	TestSupport.place_at_edge_gap(_hostile, _player, 40.0)
	_hostile.hp = 0
	assert_object(_marker.current_target()).is_same(_neutral)
	assert_bool((_marker.marker_color()) == StrikeTargetMarker.NEUTRAL_COLOR).is_true()


func test_marker_exists_only_on_the_locally_controlled_players_own_client() -> void:
	_net = NetLoopback.new(get_tree())
	var client_actor := await _net.spawn_client_owned_player()
	(
		assert_object(client_actor)
		. override_failure_message("NetLoopback failed to spawn a client-owned player")
		. is_not_null()
	)
	var server_actor: Actor = _net.server_arena.actor_for_peer(client_actor.owner_peer_id)
	(
		assert_object(client_actor.get_node_or_null(StrikeTargetMarker.NODE_NAME))
		. override_failure_message("the local player's own client should carry the marker")
		. is_not_null()
	)
	(
		assert_object(server_actor.get_node_or_null(StrikeTargetMarker.NODE_NAME))
		. override_failure_message("a remote mirror must not draw the marker")
		. is_null()
	)
