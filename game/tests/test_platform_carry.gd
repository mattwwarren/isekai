extends GdUnitTestSuite

# #1333: one actor's movement must not move another. In grounded motion mode a
# body below another is its moving platform, and a body above it is a ceiling
# that hands on its velocity; top-down bodies are neither.

const HOSTILE_ID := "enemy:carry"
const FOLLOWER_ID := "enemy:follower"
const MEASURED_ID := "enemy:measured"
const ANCHOR_ID := "npc:anchor"
const NPC_ID := "npc:waiting"
# The first two distances depend on the engine's motion bisection against
# `safe_margin` (0.08): they leave the player close enough to be a platform.
const APPROACH_START_PX := 71.03
const CONTACT_START_PX := 24.02
const CLEAR_START_PX := 64.0
## One board step down from here ends in contact with the body at the centre.
const STEP_DOWN_START_PX := 39.03
const HOLD_EPSILON := TestSupport.POSITION_EPSILON
const SETTLE_FRAMES := 3
const HOLD_FRAMES := 10
const FOLLOW_FRAMES := 30
const PRESS_FRAMES := 90
const SEPARATE_FRAMES := 60
const COAST_FRAMES := 40
const COAST_STEP_FRAME := 2
const OVERLAP_PX := 8.0
const STEP_PX := PlayerActor.TURN_MOVE_STEP_PX
const DIRECTIONS: Array[Vector2] = [Vector2.DOWN, Vector2.UP, Vector2.RIGHT, Vector2.LEFT]

var _arena: Arena
var _net: NetLoopback


func after_test() -> void:
	if _net != null:
		_net.teardown()
		_net = null
	EventSink.clear()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_step_away_after_walking_up_leaves_the_waiting_hostile_still() -> void:
	var centre := _build_room()
	var hostile := _add_hostile(centre)
	var player := _add_player(centre + Vector2(0.0, APPROACH_START_PX))
	await _settle()
	_assert_paused(_arena, hostile)
	_arena.turn_controller._begin_or_join_battle(player)
	await _step(player, Vector2.UP)
	await _step(player, Vector2.UP)
	(
		assert_float(player.edge_distance_to(hostile))
		. override_failure_message("precondition: player is not touching the hostile")
		. is_less(player.safe_margin)
	)
	_assert_at("precondition: hostile at centre", hostile, centre)
	var blocked_player := player.global_position
	await _step(player, Vector2.UP)
	_assert_at("blocked step moved the player", player, blocked_player)
	_assert_at("blocked step moved the hostile", hostile, centre)
	_assert_no_overlap(player, hostile)
	await _step_left_and_hold(player, hostile, centre)


func test_a_step_away_from_direct_contact_leaves_the_waiting_hostile_still() -> void:
	var centre := _build_room()
	var hostile := _add_hostile(centre)
	var player := _add_player(centre + Vector2(0.0, CONTACT_START_PX))
	await _settle()
	_assert_paused(_arena, hostile)
	_arena.turn_controller._begin_or_join_battle(player)
	_assert_at("precondition: hostile at centre", hostile, centre)
	_assert_at("precondition: player below", player, centre + Vector2(0.0, CONTACT_START_PX))
	await _step_left_and_hold(player, hostile, centre)


func test_walking_up_from_64px_and_stepping_away_leaves_the_hostile_still() -> void:
	var centre := _build_room()
	var hostile := _add_hostile(centre)
	var player := _add_player(centre + Vector2(0.0, CLEAR_START_PX))
	await _settle()
	_assert_paused(_arena, hostile)
	_arena.turn_controller._begin_or_join_battle(player)
	await _step(player, Vector2.UP)
	await _step(player, Vector2.UP)
	_assert_at("hostile moved on the way up", hostile, centre)
	await _step_left_and_hold(player, hostile, centre)


func test_a_tangential_step_from_beside_the_hostile_leaves_it_still() -> void:
	await _beside_case(Vector2.UP)


func test_a_step_away_from_beside_the_hostile_leaves_it_still() -> void:
	await _beside_case(Vector2.LEFT)


func test_an_ordinary_step_moves_32px_past_a_stationary_hostile() -> void:
	var centre := _build_room()
	var hostile := _add_hostile(centre)
	var player := _add_player(centre + Vector2(-96.0, 0.0))
	await _settle()
	_assert_paused(_arena, hostile)
	_arena.turn_controller._begin_or_join_battle(player)
	var before := player.global_position
	await _step(player, Vector2.UP)
	_assert_at("player did not move one step", player, before + Vector2(0.0, -STEP_PX))
	await _assert_holds("the hostile", hostile, centre, HOLD_FRAMES)


func test_a_moving_follower_does_not_carry_the_waiting_hostile_above_it() -> void:
	var centre := _build_room()
	var hostile := _add_hostile(centre)
	_assert_paused(_arena, hostile)
	await _follower_case(centre, hostile)


func test_a_moving_follower_does_not_carry_the_player_above_it() -> void:
	var centre := _build_room()
	await _follower_case(centre, _add_player(centre))


func test_a_moving_follower_does_not_carry_the_npc_above_it() -> void:
	var centre := _build_room()
	await _follower_case(centre, TestSupport.add_npc_to_arena(_arena, NPC_ID, centre))


func test_a_fleeing_enemy_does_not_carry_the_waiting_hostile_above_it() -> void:
	var centre := _build_room()
	var hostile := _add_hostile(centre)
	_assert_paused(_arena, hostile)
	await _follower_case(centre, hostile, SocialParams.FLEE_STATE, -104.0)


func test_a_step_down_onto_a_waiting_npc_does_not_push_it() -> void:
	var centre := _build_room()
	var npc := TestSupport.add_npc_to_arena(_arena, NPC_ID, centre)
	var player := _add_player(centre + Vector2(0.0, -APPROACH_START_PX))
	await _settle()
	await _step(player, Vector2.DOWN)
	_arena.turn_controller.request_player_move_step(player, Vector2.DOWN)
	var worst := 0.0
	var worst_speed := 0.0
	var min_gap := INF
	for _frame: int in 20:
		await TestSupport.advance_one_physics_frame(self)
		worst = maxf(worst, npc.global_position.distance_to(centre))
		worst_speed = maxf(worst_speed, npc.velocity.length())
		min_gap = minf(min_gap, _gap(player, npc))
	(
		assert_float(worst)
		. override_failure_message("the NPC was pushed %.3f px" % worst)
		. is_less_equal(HOLD_EPSILON)
	)
	(
		assert_float(worst_speed)
		. override_failure_message("the NPC was given %.3f px/s" % worst_speed)
		. is_less_equal(0.001)
	)
	(
		assert_float(min_gap)
		. override_failure_message("the player overlapped the NPC: gap %.3f" % min_gap)
		. is_greater_equal(-0.1)
	)
	# On unfixed code the pushed NPC then carries the stepping player along too.
	_assert_at("the player ends against the NPC", player, centre + Vector2(0.0, -CONTACT_START_PX))


func test_a_remote_players_step_leaves_the_waiting_hostile_still_on_both_peers() -> void:
	_net = NetLoopback.new(get_tree())
	var doc := _empty_doc()
	var peer_id := await _net.late_join(func() -> void: _net.server_arena.build_floor(doc))
	assert_int(peer_id).override_failure_message("loopback never connected").is_greater(0)
	if peer_id <= 0:
		return
	var turns := _net.server_arena.turn_controller
	turns.enabled = true
	var centre: Vector2 = _net.server_arena.floor_state.room_centers["room:1"]
	await _net.pump_until(
		func() -> bool:
			return (
				_net.client_arena.actor_for_peer(peer_id) != null
				and _net.client_arena.is_floor_loaded()
			)
	)
	(
		assert_bool(_net.client_arena.is_floor_loaded())
		. override_failure_message("the client never built the floor")
		. is_true()
	)
	var client_remote := _net.client_arena.actor_for_peer(peer_id) as PlayerActor
	var server_remote := _net.server_arena.actor_for_peer(peer_id) as PlayerActor
	assert_object(client_remote).is_not_null()
	assert_object(server_remote).is_not_null()
	if client_remote == null or server_remote == null:
		return
	server_remote.hp_max = TestSupport.ROOMY_CEILING
	server_remote.hp = TestSupport.ROOMY_CEILING
	# Both arenas share one physics space: the client's copies must not be solid
	# to the server's, nor its own body to the server's copy of it.
	client_remote.collision_layer = 0
	client_remote.add_collision_exception_with(server_remote)
	var start := centre + Vector2(0.0, CONTACT_START_PX)
	client_remote.position = start
	await _net.pump_until(
		func() -> bool: return server_remote.global_position.distance_to(start) < HOLD_EPSILON
	)
	# The audit takes the jump as a warp before any hostile is near it.
	await TestSupport.advance_one_physics_frame(self)
	var server_hostile := (
		_net.server_arena.floor_spawner.spawn_enemy(centre, 0, HOSTILE_ID, "husk") as EnemySquare
	)
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_id(HOSTILE_ID) != null)
	var client_hostile := _net.client_arena.actor_for_id(HOSTILE_ID) as EnemySquare
	assert_object(client_hostile).is_not_null()
	if client_hostile == null:
		return
	for child in _net.client_arena.actors.get_children():
		(child as Actor).collision_layer = 0
	await _net.advance_frames(self, SETTLE_FRAMES)
	_assert_paused(_net.server_arena, server_hostile)
	_assert_at("precondition: server hostile at centre", server_hostile, centre)
	_assert_at("precondition: client hostile at centre", client_hostile, centre)
	_assert_at("precondition: server remote below", server_remote, start)

	turns._begin_or_join_battle(server_remote)
	await _net.pump_until(func() -> bool: return client_remote.turn_input_allowed)
	var index_before := turns.turn_index
	var moved := _net.client_arena.turn_controller.request_player_move_step(
		client_remote, Vector2.LEFT
	)
	assert_bool(moved).override_failure_message("the client refused its own step").is_true()
	var worst_server := 0.0
	var worst_client := 0.0
	var frames := 0
	var held := 0
	# Sampled from the first frame, the wait for the turn included: the carry is
	# a one-frame event.
	while held < HOLD_FRAMES and frames < NodeLoopback.MAX_POLL_FRAMES:
		if turns.turn_index != index_before:
			held += 1
		await TestSupport.advance_one_physics_frame(self)
		frames += 1
		worst_server = maxf(worst_server, server_hostile.global_position.distance_to(centre))
		worst_client = maxf(worst_client, client_hostile.global_position.distance_to(centre))

	assert_int(turns.turn_index).is_equal(index_before + 1)
	(
		assert_float(worst_server)
		. override_failure_message("server hostile moved %.3f px" % worst_server)
		. is_less_equal(HOLD_EPSILON)
	)
	(
		assert_float(worst_client)
		. override_failure_message("client hostile moved %.3f px" % worst_client)
		. is_less_equal(HOLD_EPSILON)
	)
	_assert_at("server remote", server_remote, start + Vector2(-STEP_PX, 0.0))
	_assert_at("client remote", client_remote, start + Vector2(-STEP_PX, 0.0))


## `move_and_slide` at zero velocity recovers out of the safe margin every
## frame, so a walker that keeps closing it creeps the resting body along.
func test_a_walker_pressing_straight_into_a_resting_body_does_not_creep_it() -> void:
	for kind: String in ["player", "hostile", "npc"]:
		for direction: Vector2 in DIRECTIONS:
			var label := "the resting %s pressed %s" % [kind, direction]
			var centre := _build_room()
			var body := _make_body(kind, "resting")
			_arena.actors.add_child(body, true)
			body.global_position = centre
			var follower := await _add_follower(
				centre - direction * 48.0, centre + direction * 88.0
			)
			if body is EnemySquare:
				_assert_paused(_arena, body)
			_start_walking(follower)
			await _assert_holds(label, body, centre, PRESS_FRAMES)
			(
				assert_float(follower.edge_distance_to(body))
				. override_failure_message("%s: the follower never reached it" % label)
				. is_less(HOLD_EPSILON)
			)
			await _free_arena()


func test_resting_bodies_that_overlap_still_separate() -> void:
	for pair: Array in [["player", "npc"], ["hostile", "player"], ["npc", "hostile"]]:
		for axis: Vector2 in [Vector2.RIGHT, Vector2.DOWN]:
			var first := _make_body(pair[0], "first")
			var second := _make_body(pair[1], "second")
			_add_resting(first, Vector2.ZERO)
			var second_start := axis * (first.half_extent() * 2.0 - OVERLAP_PX)
			_add_resting(second, second_start)
			_assert_starts_overlapped(_gap(first, second))
			for _frame: int in SEPARATE_FRAMES:
				await TestSupport.advance_one_physics_frame(self)
			var label := "%s and %s along %s" % [pair[0], pair[1], axis]
			var gap := _gap(first, second)
			(
				assert_float(gap)
				. override_failure_message("%s still overlap: gap %.3f" % [label, gap])
				. is_greater_equal(-HOLD_EPSILON)
			)
			var furthest := maxf(
				first.global_position.length(), second.global_position.distance_to(second_start)
			)
			(
				assert_float(furthest)
				. override_failure_message("%s drifted %.3f px" % [label, furthest])
				. is_less(12.0)
			)
			first.free()
			second.free()
			await TestSupport.advance_one_physics_frame(self)


func test_a_resting_body_that_overlaps_a_wall_is_pushed_out() -> void:
	var body := _make_body("npc", "walled")
	_add_resting(body, Vector2.ZERO)
	var box := RectangleShape2D.new()
	box.size = Vector2(32.0, 200.0)
	var collision := CollisionShape2D.new()
	collision.shape = box
	var wall := auto_free(StaticBody2D.new()) as StaticBody2D
	wall.add_child(collision)
	var clear_px := body.half_extent() + box.size.x * 0.5
	wall.position = Vector2(clear_px - OVERLAP_PX, 0.0)
	add_child(wall)
	for _frame: int in SEPARATE_FRAMES:
		await TestSupport.advance_one_physics_frame(self)
	var gap := wall.global_position.x - body.global_position.x - clear_px
	(
		assert_float(gap)
		. override_failure_message("the body is still in the wall: gap %.3f" % gap)
		. is_greater_equal(-HOLD_EPSILON)
	)


func test_a_step_down_onto_a_coasting_body_does_not_launch_it() -> void:
	await _coast_case(Vector2(120.0, 0.0), Vector2(0.0, -STEP_DOWN_START_PX), Vector2.DOWN)


func test_a_step_away_does_not_carry_a_coasting_rider() -> void:
	await _coast_case(Vector2(220.0, 0.0), Vector2(0.0, CONTACT_START_PX), Vector2.LEFT)


func _empty_doc() -> Dictionary:
	var doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
	doc["spawns"] = []
	doc["events"] = []
	# Optional, and it states the removed spawns' points: left in, the client
	# refuses the synced document (`point_total_mismatch`) and builds no floor.
	doc.erase("point_total")
	return doc


## A built floor with the turn clock on; returns the 8x6 chamber's centre. The
## floor is what lets `MovementComponent` move anything in an arena.
func _build_room() -> Vector2:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.turn_controller.enabled = true
	_arena.build_floor(_empty_doc())
	(
		assert_bool(_arena.is_floor_loaded())
		. override_failure_message("precondition: the floor never loaded")
		. is_true()
	)
	return _arena.floor_state.room_centers["room:1"]


## For a case that builds several rooms: the old one leaves the physics space
## before the next goes in.
func _free_arena() -> void:
	_arena.free()
	await TestSupport.advance_one_physics_frame(self)


func _add_hostile(at: Vector2) -> EnemySquare:
	return TestSupport.add_enemy_to_arena(_arena, HOSTILE_ID, at)


func _add_player(at: Vector2) -> PlayerActor:
	var player := TestSupport.make_player()
	_arena.actors.add_child(player, true)
	player.global_position = at
	player.hp_max = TestSupport.ROOMY_CEILING
	player.hp = TestSupport.ROOMY_CEILING
	return player


func _make_body(kind: String, tag: String) -> Actor:
	match kind:
		"player":
			return auto_free(TestSupport.make_player("player:%s" % tag))
		"npc":
			return auto_free(TestSupport.make_npc("npc:%s" % tag))
	return auto_free(TestSupport.make_enemy("enemy:%s" % tag))


## Placed before it enters the tree, so the physics server never sees it
## elsewhere, with root physics off so only its `MovementComponent` runs.
func _add_resting(body: Actor, at: Vector2) -> void:
	body.position = at
	add_child(body)
	body.set_physics_process(false)


## A non-hostile enemy at `at` with an NPC at `anchor_at` to walk toward,
## settled but not yet walking.
func _add_follower(at: Vector2, anchor_at: Vector2) -> EnemySquare:
	var follower := TestSupport.add_enemy_to_arena(_arena, FOLLOWER_ID, at)
	follower.disposition = 0.5
	TestSupport.add_npc_to_arena(_arena, ANCHOR_ID, anchor_at)
	await _settle()
	return follower


## Breaks the follower into `state` with the anchor as its target.
func _start_walking(follower: EnemySquare, state := SocialParams.FOLLOW_STATE) -> void:
	follower.aim_at(_arena.actor_for_id(ANCHOR_ID))
	follower.enter_break_state(state, 1_000_000)


func _settle() -> void:
	for _frame: int in SETTLE_FRAMES:
		await TestSupport.advance_one_physics_frame(self)


func _step(player: PlayerActor, direction: Vector2) -> void:
	_arena.turn_controller.request_player_move_step(player, direction)
	await _settle()


## Distance between two box bodies' facing edges; negative when they overlap.
func _gap(a: Actor, b: Actor) -> float:
	var delta := (a.global_position - b.global_position).abs()
	return maxf(delta.x, delta.y) - a.half_extent() - b.half_extent()


func _assert_paused(arena: Arena, hostile: EnemySquare) -> void:
	(
		assert_bool(arena.turn_controller.should_pause_enemy(hostile))
		. override_failure_message("precondition: the hostile is not paused")
		. is_true()
	)


func _assert_at(message: String, actor: Actor, at: Vector2) -> void:
	(
		assert_float(actor.global_position.distance_to(at))
		. override_failure_message("%s: at %s, expected %s" % [message, actor.global_position, at])
		. is_less_equal(HOLD_EPSILON)
	)


func _assert_no_overlap(a: Actor, b: Actor) -> void:
	(
		assert_float(_gap(a, b))
		. override_failure_message("bodies overlap: gap %.3f" % _gap(a, b))
		. is_greater_equal(-0.1)
	)


func _assert_starts_overlapped(gap: float) -> void:
	(
		assert_float(gap)
		. override_failure_message("precondition: the bodies start at gap %.3f" % gap)
		. is_equal_approx(-OVERLAP_PX, 0.001)
	)


## Checks the position after every frame and reports the worst offset once.
func _assert_holds(label: String, actor: Actor, at: Vector2, frames: int) -> void:
	var worst := 0.0
	for _frame: int in frames:
		await TestSupport.advance_one_physics_frame(self)
		worst = maxf(worst, actor.global_position.distance_to(at))
	assert_float(worst).override_failure_message("%s moved %.3f px" % [label, worst]).is_less_equal(
		HOLD_EPSILON
	)


func _step_left_and_hold(player: PlayerActor, hostile: EnemySquare, centre: Vector2) -> void:
	var turns := _arena.turn_controller
	var after := player.global_position + Vector2(-STEP_PX, 0.0)
	var index := turns.turn_index
	turns.request_player_move_step(player, Vector2.LEFT)
	var worst_hostile := 0.0
	var worst_player := 0.0
	for _frame: int in HOLD_FRAMES:
		await TestSupport.advance_one_physics_frame(self)
		worst_hostile = maxf(worst_hostile, hostile.global_position.distance_to(centre))
		worst_player = maxf(worst_player, player.global_position.distance_to(after))
	(
		assert_float(worst_hostile)
		. override_failure_message("the hostile moved %.3f px" % worst_hostile)
		. is_less_equal(HOLD_EPSILON)
	)
	(
		assert_float(worst_player)
		. override_failure_message("the player is off its step by %.3f px" % worst_player)
		. is_less_equal(HOLD_EPSILON)
	)
	assert_int(turns.turn_index).is_equal(index + 1)


func _beside_case(direction: Vector2) -> void:
	var centre := _build_room()
	var hostile := _add_hostile(centre)
	var player := _add_player(centre + Vector2(-CONTACT_START_PX, 0.0))
	await _settle()
	_assert_paused(_arena, hostile)
	_arena.turn_controller._begin_or_join_battle(player)
	var before := player.global_position
	_arena.turn_controller.request_player_move_step(player, direction)
	await _assert_holds("the hostile", hostile, centre, HOLD_FRAMES)
	_assert_at("the player did not step", player, before + direction * STEP_PX)


## A follower touching `rider` from below walks right in break `state`: toward an
## anchor `anchor_px` to its right, or in flight from one to its left.
func _follower_case(
	centre: Vector2, rider: Actor, state := SocialParams.FOLLOW_STATE, anchor_px := 104.0
) -> void:
	var start := centre + Vector2(0.0, CONTACT_START_PX)
	var follower := await _add_follower(start, start + Vector2(anchor_px, 0.0))
	_assert_at("precondition: rider at centre", rider, centre)
	_start_walking(follower, state)
	await _assert_holds("the rider", rider, centre, FOLLOW_FRAMES)
	(
		assert_float(follower.global_position.x)
		. override_failure_message("the follower never moved: %s" % follower.global_position)
		. is_greater(start.x + 16.0)
	)


## A coasting body must come to rest where it does alone, whatever a player
## at `player_offset` does beside it. These two cases alone guard the floating
## motion mode: a resting body never reaches `move_and_slide`, so the others hold
## in grounded mode too.
func _coast_case(velocity: Vector2, player_offset: Vector2, direction: Vector2) -> void:
	var beside := await _coast_rest(velocity, player_offset, direction)
	var alone := await _coast_rest(velocity)
	(
		assert_float(alone.x)
		. override_failure_message("precondition: the body never coasted")
		. is_greater(1.0)
	)
	var moved := beside.distance_to(alone)
	(
		assert_float(moved)
		. override_failure_message("the player moved the coasting body %.3f px" % moved)
		. is_less_equal(1.0)
	)


## Where the coasting body stops, as an offset from its start. No player at all
## when `direction` is zero. Only the rest position is compared: a stalled main
## loop pays back several ticks in one await, so two runs' frames do not line up.
func _coast_rest(
	velocity: Vector2, player_offset := Vector2.ZERO, direction := Vector2.ZERO
) -> Vector2:
	var centre := _build_room()
	var measured := TestSupport.add_enemy_to_arena(_arena, MEASURED_ID, centre)
	measured.disposition = 0.5
	measured.set_physics_process(false)
	var player: PlayerActor = null
	if direction != Vector2.ZERO:
		player = _add_player(centre + player_offset)
	await _settle()
	measured.velocity = velocity
	var start := measured.global_position
	for frame: int in COAST_FRAMES:
		if player != null and frame == COAST_STEP_FRAME:
			var moved := _arena.turn_controller.request_player_move_step(player, direction)
			assert_bool(moved).override_failure_message("the player never stepped").is_true()
		await TestSupport.advance_one_physics_frame(self)
	(
		assert_bool(measured.velocity.is_zero_approx())
		. override_failure_message("precondition: still coasting at %s" % measured.velocity)
		. is_true()
	)
	var rest := measured.global_position - start
	await _free_arena()
	return rest
