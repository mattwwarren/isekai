extends GdUnitTestSuite

## A rider a typed blow lands on a hostile (RFC 0014 B1) reaches a remote client
## and a late joiner (D-JOIN) by the always-mode synchronizer
## `enemy_square.tscn` lists `stat_modifiers` on (RFC 0014 B4), the
## `attributes`/`resist` precedent (`test_networking_hostile_attributes.gd`).
## The list is written and expired only on the authority (D-AUTH), and the
## client's mark (`RiderMark.tint`) reads its own replicated copy: a rider that
## leaves the server's list leaves the client's colour too.

const FIXTURE_FORMAT := "%s/fixtures/floor/valid/%s"
const BASIC_FIXTURE := "01_basic.json"
const HOSTILE_ID := TestSupport.ROOM_ONE_HOSTILE_ID
## `BlowRider.ATTR_MAGNITUDES`' `turns`: own turns a rider lasts.
const RIDER_TURNS := 3

var _net: NetLoopback


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	_net.teardown()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_live_client_reads_the_heat_rider_and_draws_its_mark() -> void:
	var hostiles := await _live_hostiles(["heat"])
	if hostiles.is_empty():
		return
	var client_hostile: Actor = hostiles["client"]

	assert_array(client_hostile.stat_modifiers).has_size(1)
	assert_str(str(client_hostile.stat_modifiers[0]["skill"])).is_equal("rider:heat")
	var base := client_hostile.body_color()
	(
		assert_bool(RiderMark.tint(client_hostile, base).is_equal_approx(base))
		. override_failure_message("the client's copy has to draw the heat mark")
		. is_false()
	)


func test_a_rider_expired_on_the_server_leaves_the_clients_mark() -> void:
	var hostiles := await _live_hostiles(["heat"])
	if hostiles.is_empty():
		return
	var server_hostile: Actor = hostiles["server"]
	var client_hostile: Actor = hostiles["client"]

	var clock := TimelineClock.new()
	for _turn in RIDER_TURNS:
		clock.advance(server_hostile)

	assert_array(server_hostile.stat_modifiers).is_empty()
	await _net.pump_until(func() -> bool: return client_hostile.stat_modifiers.is_empty())
	assert_array(client_hostile.stat_modifiers).is_empty()
	var base := client_hostile.body_color()
	assert_that(RiderMark.tint(client_hostile, base)).is_equal(base)


func test_heat_and_chill_together_reach_the_client_in_list_order() -> void:
	var hostiles := await _live_hostiles(["heat", "chill"])
	if hostiles.is_empty():
		return
	var server_hostile: Actor = hostiles["server"]
	var client_hostile: Actor = hostiles["client"]

	var types: Array[String] = []
	for entry: Variant in client_hostile.stat_modifiers:
		types.append(RiderMark.type_of(entry))
	assert_array(types).is_equal(["heat", "chill"])
	var base := client_hostile.body_color()
	var expected := base.lerp(RiderMark.COLOR_HEAT, RiderMark.STRENGTH).lerp(
		RiderMark.COLOR_CHILL, RiderMark.STRENGTH
	)
	expected.a = base.a
	var tinted := RiderMark.tint(client_hostile, base)
	(
		assert_bool(tinted.is_equal_approx(expected))
		. override_failure_message("expected %s, got %s" % [expected, tinted])
		. is_true()
	)
	assert_that(tinted).is_equal(RiderMark.tint(server_hostile, server_hostile.body_color()))


func test_a_late_joiner_reads_the_rider_and_draws_its_mark() -> void:
	var doc := _fixture()
	var peer_id := await _net.late_join(
		func() -> void:
			_net.server_arena.build_floor(doc)
			BlowRider.attach(_net.server_arena.actor_for_id(HOSTILE_ID), "heat", 1.0)
	)
	assert_int(peer_id).override_failure_message("late joiner never connected").is_greater(0)
	if peer_id <= 0:
		return
	var server_hostile := _net.server_arena.actor_for_id(HOSTILE_ID)
	assert_object(server_hostile).is_not_null()
	if server_hostile == null:
		return
	assert_array(server_hostile.stat_modifiers).has_size(1)

	var client_hostile := await _net.client_actor_when(
		HOSTILE_ID,
		func(actor: Actor) -> bool: return actor.stat_modifiers == server_hostile.stat_modifiers
	)
	assert_object(client_hostile).is_not_null()
	if client_hostile == null:
		return
	assert_array(client_hostile.stat_modifiers).is_equal(server_hostile.stat_modifiers)
	var base := client_hostile.body_color()
	(
		assert_bool(RiderMark.tint(client_hostile, base).is_equal_approx(base))
		. override_failure_message("the late joiner's copy has to draw the heat mark")
		. is_false()
	)


## D-AUTH: a client's copy takes its riders by replication only.
func test_a_client_attaching_a_rider_changes_nothing() -> void:
	var hostiles := await _live_hostiles(["heat"])
	if hostiles.is_empty():
		return
	var client_hostile: Actor = hostiles["client"]
	assert_bool(ActorAttributes.is_replica(client_hostile)).is_true()
	var held := client_hostile.stat_modifiers.duplicate(true)

	BlowRider.attach(client_hostile, "chill", 1.0)
	BlowRider.attach(client_hostile, "heat", 2.0)
	StatModifiers.clear(client_hostile)

	assert_array(client_hostile.stat_modifiers).is_equal(held)


## A connected client, the basic floor built on the server, `types` attached to
## the room-one hostile in order, and the client's copy once its list matches.
## `{server, client}`, or `{}` once a failed assertion has already been made.
func _live_hostiles(types: Array) -> Dictionary:
	var client_player := await _net.spawn_client_owned_player()
	assert_object(client_player).override_failure_message("loopback never connected").is_not_null()
	if client_player == null:
		return {}
	_net.server_arena.build_floor(_fixture())
	var server_hostile := _net.server_arena.actor_for_id(HOSTILE_ID)
	assert_object(server_hostile).is_not_null()
	if server_hostile == null:
		return {}
	for type: String in types:
		BlowRider.attach(server_hostile, type, 1.0)
	assert_array(server_hostile.stat_modifiers).has_size(types.size())

	var client_hostile := await _net.client_actor_when(
		HOSTILE_ID,
		func(actor: Actor) -> bool:
			return (
				not actor.stat_modifiers.is_empty()
				and actor.stat_modifiers == server_hostile.stat_modifiers
			)
	)
	assert_object(client_hostile).override_failure_message("the rider never arrived").is_not_null()
	if client_hostile == null:
		return {}
	assert_array(client_hostile.stat_modifiers).is_equal(server_hostile.stat_modifiers)
	return {"server": server_hostile, "client": client_hostile}


func _fixture() -> Dictionary:
	return TestSupport.make_floor_doc(
		FIXTURE_FORMAT % [ContractLoader.contract_dir(), BASIC_FIXTURE]
	)
