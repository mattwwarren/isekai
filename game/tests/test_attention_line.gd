extends GdUnitTestSuite

# Observe's payoff. A hidden field is not a reveal, so an observed square draws
# a line toward whatever it is watching — but only on the client of the player
# who did the observing, which is what the two-peer loopback below can actually
# tell apart. Never baked into `player_actor.tscn`, or every peer's mirror of
# every player would draw everyone else's reveal.

var _net: TestSupport.NetLoopback
var _arena: Arena
var _player: PlayerActor
var _watcher: EnemySquare
var _watched: EnemySquare
var _line: AttentionLine


func before_test() -> void:
	EventSink.clear()


func after_test() -> void:
	if _net != null:
		_net.teardown()
		_net = null
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_attention_line_exists_only_on_the_locally_controlled_players_own_client() -> void:
	_net = TestSupport.NetLoopback.new(get_tree())
	var client_actor := await _net.spawn_client_owned_player()
	(
		assert_object(client_actor)
		. override_failure_message("NetLoopback failed to spawn a client-owned player")
		. is_not_null()
	)
	var server_actor: Actor = _net.server_arena.actor_for_peer(client_actor.owner_peer_id)
	(
		assert_object(client_actor.get_node_or_null("AttentionLine"))
		. override_failure_message("the observing peer's own body should carry the line")
		. is_not_null()
	)
	(
		assert_object(server_actor.get_node_or_null("AttentionLine"))
		. override_failure_message("a remote peer's mirror must not draw another player's reveal")
		. is_null()
	)


func test_visible_segments_is_empty_when_nothing_is_observed() -> void:
	_build_local_scene()
	(
		assert_array(_line.visible_segments())
		. override_failure_message("a square nobody has observed reveals nothing")
		. is_empty()
	)


func test_visible_segments_includes_a_target_inside_the_window_and_omits_it_once_expired() -> void:
	_build_local_scene()
	_observe(_watcher, _watched)

	var segments := _line.visible_segments()
	assert_array(segments).has_size(1)
	var segment: Dictionary = segments[0]
	(
		assert_vector(segment["from"])
		. override_failure_message("the line starts at the observed square, not at the observer")
		. is_equal(_watcher.global_position)
	)
	assert_vector(segment["to"]).is_equal(_watched.global_position)

	# The line runs its own local countdown per peer rather than comparing the
	# authority's raw deadline against this process's clock (see
	# AttentionLine._is_revealed) — so what expires the reveal here is that
	# local countdown running out, while the raw value left in `observed_by`
	# still looks perfectly fresh.
	_line._reveal_tracker._until_ms[_watcher.actor_id] = Time.get_ticks_msec() - 1
	(
		assert_array(_line.visible_segments())
		. override_failure_message("the reveal is a 20s window, not a permanent unlock")
		. is_empty()
	)


## The mechanism's whole premise is that a fresh observe re-arms the countdown
## rather than leaving whatever was already running to expire on its own —
## poking `_reveal_tracker._until_ms` down to a whisker and then forcing a
## second raw change is how the suite already fakes time passing without a
## real observed partial expiry (see `_observe` and the expiry poke above).
func test_a_fresh_observe_renews_an_already_running_local_countdown() -> void:
	_build_local_scene()
	_observe(_watcher, _watched)
	assert_array(_line.visible_segments()).has_size(1)

	var stale_deadline := Time.get_ticks_msec() + 50
	_line._reveal_tracker._until_ms[_watcher.actor_id] = stale_deadline

	# A second observe rewrites `observed_by`'s raw deadline — the only signal
	# `_is_revealed` has that a fresh mark landed. A distinctly different TTL
	# (not the same 20s `_observe` used above) guarantees the raw value differs
	# even if both calls land in the same millisecond.
	_watcher.observed_by[_player.actor_id] = Time.get_ticks_msec() + 45000

	assert_array(_line.visible_segments()).has_size(1)
	(
		assert_int(int(_line._reveal_tracker._until_ms[_watcher.actor_id]))
		. override_failure_message(
			"a fresh observe should re-arm the countdown, not leave the stale one running"
		)
		. is_greater(stale_deadline)
	)


func test_visible_segments_omits_a_target_with_no_attention_id() -> void:
	_build_local_scene()
	_observe(_watcher, _watched)
	_watcher.attention_id = ""
	(
		assert_array(_line.visible_segments())
		. override_failure_message("no target means no line")
		. is_empty()
	)


func test_visible_segments_clips_to_four_tiles() -> void:
	_build_local_scene()
	_watched.global_position = Vector2(60.0, 400.0)
	_observe(_watcher, _watched)

	# 4 tiles * 32px/tile. Literal, not Arena.TILE_PX, so a regression in the
	# tile size can't move both sides of the assertion together. Track by hand
	# if TILE_PX ever changes.
	var reach := 128.0
	var segment: Dictionary = _line.visible_segments()[0]
	(
		assert_float(_watcher.global_position.distance_to(segment["to"]))
		. override_failure_message("a line across the whole arena is a map, not a reveal")
		. is_equal_approx(reach, 0.001)
	)
	(
		assert_vector(segment["to"])
		. override_failure_message("clipping shortens the line, it must not bend it")
		. is_equal_approx(_watcher.global_position + Vector2.DOWN * reach, Vector2(0.001, 0.001))
	)


func test_a_target_inside_four_tiles_is_not_clipped() -> void:
	_build_local_scene()
	_watched.global_position = Vector2(60.0, 40.0)
	_observe(_watcher, _watched)

	var segment: Dictionary = _line.visible_segments()[0]
	assert_vector(segment["to"]).is_equal_approx(_watched.global_position, Vector2(0.001, 0.001))


## The geometry cases need no second peer — only an observer, something it has
## observed, and something that square is attending to.
func _build_local_scene() -> void:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_watcher = auto_free(TestSupport.make_enemy("enemy:watcher"))
	_arena.actors.add_child(_watcher, true)
	_watched = auto_free(TestSupport.make_enemy("enemy:watched"))
	_arena.actors.add_child(_watched, true)
	_player.global_position = Vector2.ZERO
	_watcher.global_position = Vector2(60.0, 0.0)
	_watched.global_position = Vector2(120.0, 0.0)
	_line = AttentionLine.new()
	_line.owner_actor = _player
	_line.ttl_ms = _player.verb_controller.social_params.observed_by_ttl_ms
	_player.add_child(_line)


## The state observe would have left behind, poked directly — the same
## internal-deadline convention `test_ms_since_last_verb_measures_the_gap` uses.
func _observe(watcher: Actor, watched: Actor) -> void:
	watcher.observed_by[_player.actor_id] = Time.get_ticks_msec() + 20000
	watcher.attention_id = watched.actor_id
