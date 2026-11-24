extends GdUnitTestSuite

# The build screen's slots lines (RFC 0011 B2): how many skills the
# body keeps through a death and, once buying is unlocked and the body holds
# fewer than five, what one more costs, in the plain register. Nothing shows
# before a `slots` object arrives. A screen reads only its own body's entry, on
# the host and on a joining peer alike (D-BODY). The state under it is
# `test_body_slots.gd`.

const ACTOR := "player:built"
const OTHER := "player:other"
const SEED := 20261006

var _arena: Arena
var _player: PlayerActor
var _net: NetLoopback = null


func before_test() -> void:
	SkillLedger.clear()
	EventSink.clear()
	GameBootstrap.suppress_intro = false
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(SEED)
	_player = auto_free(TestSupport.make_player(ACTOR))
	_arena.actors.add_child(_player, true)


## The loopback goes first, for `test_taunt_card.gd`'s reason; then two idle
## frames, since the screens rebuild in place and free on one.
func after_test() -> void:
	if _net != null:
		_net.teardown()
	_net = null
	await get_tree().process_frame
	await get_tree().process_frame
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	GameBootstrap.suppress_intro = false
	TestSupport.assert_input_flag_clear(self)


func test_no_slots_object_shows_no_slots_line_and_no_price() -> void:
	var text := _refreshed_text(_player)

	assert_str(text).not_contains(_held_prefix())
	assert_str(text).not_contains(_price_prefix())


func test_locked_slots_show_the_held_count_and_no_price() -> void:
	_store(_arena, ACTOR, {"held": 2, "unlocked": false, "next_price": 30.0})

	var text := _refreshed_text(_player)

	assert_str(text).contains(RunSlots.held_line(2))
	assert_str(text).not_contains(_price_prefix())


func test_unlocked_slots_show_the_held_count_and_the_next_price() -> void:
	_store(_arena, ACTOR, {"held": 2, "unlocked": true, "next_price": 30.0})

	var text := _refreshed_text(_player)

	assert_str(text).contains(RunSlots.held_line(2))
	assert_str(text).contains(RunSlots.PRICE_LINE % 30.0)


## R1: `next_price` is meaningful only below five, so at five the price hides
## even with buying unlocked.
func test_five_held_hides_the_price_even_when_unlocked() -> void:
	_store(_arena, ACTOR, {"held": 5, "unlocked": true, "next_price": 99.0})

	var text := _refreshed_text(_player)

	assert_str(text).contains(RunSlots.held_line(5))
	assert_str(text).not_contains(_price_prefix())


func test_another_bodys_slots_never_show_on_this_bodys_screen() -> void:
	_store(_arena, OTHER, {"held": 4, "unlocked": true, "next_price": 70.0})

	assert_str(_refreshed_text(_player)).not_contains(_held_prefix())

	_store(_arena, ACTOR, {"held": 2, "unlocked": true, "next_price": 30.0})
	var text := _refreshed_text(_player)

	assert_str(text).contains(RunSlots.held_line(2))
	assert_str(text).not_contains(RunSlots.held_line(4))
	assert_str(text).not_contains(RunSlots.PRICE_LINE % 70.0)


func test_a_cleared_entry_hides_both_lines_again() -> void:
	_store(_arena, ACTOR, {"held": 3, "unlocked": true, "next_price": 50.0})
	assert_str(_refreshed_text(_player)).contains(RunSlots.held_line(3))

	RunSlots.clear(_arena.run_state.body_slots, ACTOR)
	var text := _refreshed_text(_player)

	assert_str(text).not_contains(_held_prefix())
	assert_str(text).not_contains(_price_prefix())


## Two peers over a real ENet loopback: the authority stores each body's slots
## and syncs them, and each screen shows its own body's, never the other's.
func test_each_peer_shows_its_own_bodys_slots_and_never_the_others() -> void:
	_net = NetLoopback.new(get_tree())
	var client_body := await _net.spawn_client_owned_player() as PlayerActor
	assert_object(client_body).override_failure_message("the client never spawned").is_not_null()
	if client_body == null:
		return
	var host := _net.server_arena.floor_spawner.spawn_player(1) as PlayerActor
	var guest := _net.server_arena.actor_for_peer(client_body.owner_peer_id) as PlayerActor
	assert_object(guest).is_not_null()
	if guest == null:
		return

	_net.server_arena._on_slots_received(
		host.actor_id, {"held": 4, "unlocked": true, "next_price": 70.0}
	)
	_net.server_arena._on_slots_received(
		guest.actor_id, {"held": 2, "unlocked": true, "next_price": 30.0}
	)
	await _net.pump_until(
		func() -> bool:
			return RunSlots.held_for(_net.client_arena.run_state.body_slots, guest.actor_id) == 2
	)

	var client_text := _refreshed_text(client_body)
	assert_str(client_text).contains(RunSlots.held_line(2))
	assert_str(client_text).contains(RunSlots.PRICE_LINE % 30.0)
	assert_str(client_text).not_contains(RunSlots.held_line(4))
	assert_str(client_text).not_contains(RunSlots.PRICE_LINE % 70.0)
	var host_text := _refreshed_text(host)
	assert_str(host_text).contains(RunSlots.held_line(4))
	assert_str(host_text).contains(RunSlots.PRICE_LINE % 70.0)
	assert_str(host_text).not_contains(RunSlots.held_line(2))
	assert_str(host_text).not_contains(RunSlots.PRICE_LINE % 30.0)


## A peer joining after the authority stored its body's slots reads them from
## its first run snapshot (D-JOIN): nothing waits for the oracle to repeat them.
func test_a_joiner_reads_slots_stored_before_it_arrived() -> void:
	_net = NetLoopback.new(get_tree())
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	if port <= 0:
		return
	var peer_id := _net.client_api.get_unique_id()
	# `FloorSpawner._spawn_player_node`'s own naming, so the entry is stored
	# before the body it belongs to exists anywhere.
	var actor_id := "player:%d" % peer_id
	_store(_net.server_arena, actor_id, {"held": 3, "unlocked": true, "next_price": 50.0})

	_net.server_arena.floor_spawner.spawn_player(peer_id)
	await _net.pump_until(
		func() -> bool:
			return (
				_net.client_arena.actor_for_peer(peer_id) != null
				and RunSlots.has_entry(_net.client_arena.run_state.body_slots, actor_id)
			)
	)

	var client_body := _net.client_arena.actor_for_peer(peer_id) as PlayerActor
	assert_object(client_body).is_not_null()
	if client_body == null:
		return
	assert_str(client_body.actor_id).is_equal(actor_id)
	var text := _refreshed_text(client_body)
	assert_str(text).contains(RunSlots.held_line(3))
	assert_str(text).contains(RunSlots.PRICE_LINE % 50.0)


## One held reads singular: a capacity in the plain register, not a past event.
func test_one_held_reads_as_a_singular_capacity() -> void:
	_store(_arena, ACTOR, {"held": 1, "unlocked": false, "next_price": 0.0})

	var text := _refreshed_text(_player)

	assert_str(text).contains("If you die, you can keep 1 skill")
	assert_str(text).not_contains("kept through")
	assert_str(text).not_contains("keep 1 skills")
	assert_str(text).not_contains(_price_prefix())


func test_two_or_more_held_read_as_a_plural_capacity() -> void:
	for held: int in [2, 3, 5]:
		_store(_arena, ACTOR, {"held": held, "unlocked": false, "next_price": 0.0})

		var text := _refreshed_text(_player)

		assert_str(text).contains("If you die, you can keep %d skills" % held)
		assert_str(text).not_contains("kept through")


func test_the_price_line_is_unchanged_by_the_capacity_wording() -> void:
	_store(_arena, ACTOR, {"held": 2, "unlocked": true, "next_price": 30.0})

	var text := _refreshed_text(_player)

	assert_str(text).contains(
		"One more costs 30 proficiency, taken from the skills you do not keep"
	)
	assert_str(text).contains(RunSlots.PRICE_LINE % 30.0)


func _store(arena: Arena, actor_id: String, slots: Dictionary) -> void:
	RunSlots.store(arena.run_state.body_slots, actor_id, slots)


func _refreshed_text(body: PlayerActor) -> String:
	var screen := body.screens.build_screen()
	(
		assert_object(screen)
		. override_failure_message("%s has no build screen" % body.actor_id)
		. is_not_null()
	)
	if screen == null:
		return ""
	screen.refresh()
	return screen._content.text


func _held_prefix() -> String:
	return RunSlots.HELD_LINE_MANY.get_slice("%", 0)


func _price_prefix() -> String:
	return RunSlots.PRICE_LINE.get_slice("%", 0)
