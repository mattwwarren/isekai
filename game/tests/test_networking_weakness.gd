extends GdUnitTestSuite

## Observe's weakness word on every peer (RFC 0012 B5, D-TYPE, D-JOIN). The word
## is derived on each peer from the hostile's replicated `resist` and the
## replicated `observed_by` window, so nothing new rides the wire: these cases pin
## that a remote client, the host and a late joiner each read the word on their
## own screen after their own server-side observe, and that nobody reads another
## player's. Every observe is the real verb on the authority, not a hand-stamped
## window. The authority's logic is `test_observe_weakness.gd`.
##
## Fixture 09's first spawn is a hostile whose table is `heat: 0.5, chill: -0.5`:
## heat is resisted, so it is never a weakness, and chill is the 1.5x one.

const FIXTURE_FORMAT := "%s/fixtures/floor/valid/%s"
const WEAK_FIXTURE := "09_hostile_attributes_and_resist.json"
const PLAIN_FIXTURE := "01_basic.json"
const HOSTILE_ID := TestSupport.ROOM_ONE_HOSTILE_ID
const READOUT := WeaknessReadout.NODE_NAME
## Well inside observe's reach, so a refusal is never a placement accident.
const GAP_PX := 20.0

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


func test_only_the_observers_own_client_carries_a_readout() -> void:
	var client_actor := await _net.spawn_client_owned_player()
	assert_object(client_actor).override_failure_message("loopback never connected").is_not_null()
	if client_actor == null:
		return
	var server_actor: Actor = _net.server_arena.actor_for_peer(client_actor.owner_peer_id)

	(
		assert_object(client_actor.get_node_or_null(READOUT))
		. override_failure_message("the observing peer's own body should carry the readout")
		. is_not_null()
	)
	(
		assert_object(server_actor.get_node_or_null(READOUT))
		. override_failure_message("a remote peer's mirror must not show another player's reveal")
		. is_null()
	)


func test_a_remote_client_reads_the_word_after_the_authority_observes() -> void:
	var client_player := await _connect_and_build(_fixture(WEAK_FIXTURE))
	if client_player == null:
		return
	var server_player := _net.server_arena.actor_for_peer(client_player.owner_peer_id)
	var server_hostile := _net.server_arena.actor_for_id(HOSTILE_ID)

	_observe_on_the_server(server_player, server_hostile)
	await _net.pump_until(func() -> bool: return not _words_of(client_player).is_empty())

	var words := _words_of(client_player)
	assert_array(words).has_size(1)
	if words.is_empty():
		return
	assert_str(words[0]["word"]).is_equal("chill")
	assert_str(words[0]["word"]).is_equal(Attack.weakness_of(server_hostile.resist))
	assert_str(words[0]["actor_id"]).is_equal(HOSTILE_ID)
	var digits := RegEx.create_from_string("[0-9]")
	assert_object(digits.search(WeaknessReadout.text_for(words[0]["word"]))).is_null()


func test_the_hosts_own_player_reads_the_same_word() -> void:
	var client_player := await _connect_and_build(_fixture(WEAK_FIXTURE))
	if client_player == null:
		return
	var server_hostile := _net.server_arena.actor_for_id(HOSTILE_ID)
	var server_host := _net.server_arena.floor_spawner.spawn_player(1) as PlayerActor
	assert_object(server_host.get_node_or_null(READOUT)).is_not_null()

	_observe_on_the_server(server_host, server_hostile)

	var host_words := _words_of(server_host)
	assert_array(host_words).has_size(1)
	if not host_words.is_empty():
		assert_str(host_words[0]["word"]).is_equal("chill")
	# The client has seen the host's window arrive and still reads nothing: the
	# window is the host's, not its own.
	var client_hostile := _net.client_arena.actor_for_id(HOSTILE_ID)
	await _net.pump_until(
		func() -> bool: return client_hostile.observed_by.has(server_host.actor_id)
	)
	assert_bool(client_hostile.observed_by.has(server_host.actor_id)).is_true()
	assert_array(_words_of(client_player)).is_empty()


## D-JOIN: `resist` and `observed_by` both arrive by spawn on a joiner, so the
## first thing it observes reads like anyone's.
func test_a_late_joiner_who_observes_reads_the_word() -> void:
	var doc := _fixture(WEAK_FIXTURE)
	var peer_id := await _net.late_join(func() -> void: _net.server_arena.build_floor(doc))
	assert_int(peer_id).override_failure_message("late joiner never connected").is_greater(0)
	if peer_id <= 0:
		return
	var expected := _resist_of(doc)
	var client_hostile := await _net.client_actor_when(
		HOSTILE_ID, func(actor: Actor) -> bool: return actor.resist == expected
	)
	assert_object(client_hostile).is_not_null()
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null)
	var client_player := _net.client_arena.actor_for_peer(peer_id)
	assert_object(client_player).is_not_null()
	if client_hostile == null or client_player == null:
		return
	assert_dict(client_hostile.resist).is_equal(expected)

	_observe_on_the_server(
		_net.server_arena.actor_for_peer(peer_id), _net.server_arena.actor_for_id(HOSTILE_ID)
	)
	await _net.pump_until(func() -> bool: return not _words_of(client_player).is_empty())

	var words := _words_of(client_player)
	assert_array(words).has_size(1)
	if not words.is_empty():
		assert_str(words[0]["word"]).is_equal("chill")


func test_a_hostile_with_no_weakness_shows_nothing_on_the_client() -> void:
	var client_player := await _connect_and_build(_fixture(PLAIN_FIXTURE))
	if client_player == null:
		return
	var server_player := _net.server_arena.actor_for_peer(client_player.owner_peer_id)
	var server_hostile := _net.server_arena.actor_for_id(HOSTILE_ID)
	var client_hostile := _net.client_arena.actor_for_id(HOSTILE_ID)

	_observe_on_the_server(server_player, server_hostile)
	# The window has arrived, so an empty readout is a verdict on the table and
	# not on a reveal that has not reached this peer yet.
	await _net.pump_until(
		func() -> bool: return client_hostile.is_observed_by(client_player.actor_id)
	)

	assert_bool(client_hostile.is_observed_by(client_player.actor_id)).is_true()
	assert_array(_words_of(client_player)).is_empty()


## A connected client-owned body and `doc` built and replicated to it. Null if the
## loopback never connected, after the failing assertion.
func _connect_and_build(doc: Dictionary) -> PlayerActor:
	var client_player := await _net.spawn_client_owned_player() as PlayerActor
	assert_object(client_player).override_failure_message("loopback never connected").is_not_null()
	if client_player == null:
		return null
	_net.server_arena.build_floor(doc)
	var client_hostile := await _net.client_actor_when(
		HOSTILE_ID, func(actor: Actor) -> bool: return actor.resist == _resist_of(doc)
	)
	(
		assert_object(client_hostile)
		. override_failure_message("the hostile never arrived")
		. is_not_null()
	)
	if client_hostile == null:
		return null
	return client_player


## The real verb on the authority, with the hostile moved beside the observer
## first. The hostile is server-simulated, where a client-owned body's position
## belongs to its client, so it is the hostile that moves. Asserts `success`, so a
## gated `{}` is not mistaken for an observe that changed nothing.
func _observe_on_the_server(server_player: PlayerActor, server_hostile: Actor) -> void:
	TestSupport.place_at_edge_gap(server_hostile, server_player, GAP_PX)
	var event := server_player.verb_controller.resolve("observe", {"target": server_hostile})
	assert_str(event.get("outcome", "")).is_equal("success")


func _words_of(player: PlayerActor) -> Array[Dictionary]:
	var readout: WeaknessReadout = player.get_node_or_null(READOUT)
	if readout == null:
		return []
	return readout.visible_words()


## The fixture's first spawn's table as floats, as the replicated copy holds it;
## `{}` when the spawn names none.
func _resist_of(doc: Dictionary) -> Dictionary:
	var table: Dictionary = doc["spawns"][0].get(ActorAttributes.RESIST_KEY, {})
	var floats := {}
	for type: String in table:
		floats[type] = float(table[type])
	return floats


func _fixture(file_name: String) -> Dictionary:
	return TestSupport.make_floor_doc(FIXTURE_FORMAT % [ContractLoader.contract_dir(), file_name])
