extends GdUnitTestSuite

# The two-body fight fixture is one physics space with the same host on both
# peers: the server's authority body and the client's replicated copy coincide
# at the origin. Left collidable, the host is depenetrated off its own copy and
# walks out of its hostile's strike range, so the tell the loopback cases
# assert on never lands (#1054). The raw `spawn_two_body_fight` has to hold the
# host where the fight put it, the same as `NetLoopback.fight` always has.

const FRAMES_UNDER_LOAD := 30


func before_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()


func after_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


func test_the_host_stays_where_the_fight_put_it_and_both_tells_land() -> void:
	var net := NetLoopback.new(get_tree())
	var fight := await net.spawn_two_body_fight()
	assert_bool(fight.is_empty()).is_false()
	if fight.is_empty():
		net.teardown()
		return
	var server_remote: PlayerActor = fight[NetLoopback.SERVER_REMOTE_KEY]
	var server_host: PlayerActor = fight[NetLoopback.SERVER_HOST_KEY]
	var turns := net.server_arena.turn_controller

	# Physics keeps stepping while the case waits: more steps is what a loaded
	# host runs per frame, and each is a chance to push an overlapping body.
	await net.advance_frames(self, FRAMES_UNDER_LOAD)
	(
		assert_vector(server_host.global_position)
		. override_failure_message("the host was pushed off its client copy")
		. is_equal_approx(Vector2.ZERO, NetLoopback.NEAR)
	)
	(
		assert_vector(server_remote.global_position)
		. override_failure_message("the remote body drifted off its spot")
		. is_equal_approx(NetLoopback.REMOTE_AT, NetLoopback.NEAR)
	)

	turns.request_player_move(server_host.actor_id)
	net.request_move(server_remote)
	await net.pump_until(func() -> bool: return turns.turn_index == 3)
	assert_int(turns.turn_index).is_equal(3)
	(
		assert_bool(server_host.hp < server_host.hp_max)
		. override_failure_message("the host drifted out of strike range; its tell never landed")
		. is_true()
	)
	(
		assert_bool(server_remote.hp < server_remote.hp_max)
		. override_failure_message("the remote's tell never landed after its decision")
		. is_true()
	)
	net.teardown()


func test_the_raw_helper_leaves_the_host_as_collision_free_as_fight_does() -> void:
	var net := NetLoopback.new(get_tree())
	var fight := await net.spawn_two_body_fight()
	assert_bool(fight.is_empty()).is_false()
	if fight.is_empty():
		net.teardown()
		return
	var server_host: PlayerActor = fight[NetLoopback.SERVER_HOST_KEY]
	(
		assert_int(server_host.collision_mask)
		. override_failure_message("the host still collides with its own client copy")
		. is_equal(0)
	)
	net.teardown()
