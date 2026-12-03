extends GdUnitTestSuite

## #1121: the authority's next unheld press on the real ENet loopback.

const FIRST := "skill:preview-first"
const SECOND := "skill:preview-second"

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


func test_guest_waits_for_its_first_snapshot() -> void:
	var port := await _net.connect_peers()
	assert_int(port).is_greater(0)
	var peer := _net.client_api.get_unique_id()
	var server := _net.server_arena.floor_spawner.spawn_player(peer) as PlayerActor
	server.set_process(false)
	await _net.pump_until(func() -> bool: return _net.client_arena.actor_for_peer(peer) != null)
	var guest := _net.client_arena.actor_for_peer(peer) as PlayerActor
	assert_object(guest).is_not_null()
	assert_bool(FirePreview.available(guest)).is_false()

	server.set_process(true)
	await _net.pump_until(func() -> bool: return FirePreview.available(guest))
	assert_bool(FirePreview.available(guest)).is_true()
	assert_dict(FirePreview.read(guest)).is_equal(FirePreview.read(server))


func test_guest_panel_and_touch_use_the_authoritys_preview_without_its_history() -> void:
	var joined := await _net.joined(self)
	var server := joined[0] as PlayerActor
	var guest := joined[1] as PlayerActor
	_grant(server, FIRST, "Ember Step", 4.0)
	_grant(server, SECOND, "Gale Veil", 7.0)
	TestSupport.prime_dodge_burst(server)
	TestSupport.set_pools(server, 100.0, 100.0)
	await _wait_for_ids(guest, [FIRST, SECOND])
	var expected := FirePreview.read(server)
	assert_dict(FirePreview.read(guest)).is_equal(expected)
	assert_float(expected["mana"]).is_equal(11.0)

	# Two peer roots share the autoload in this harness. Remove the history
	# after delivery to model the guest process's genuinely empty EventSink.
	server.set_process(false)
	EventSink.clear()
	assert_array(EffectInterpreter.select_fired(guest)["ids"]).is_empty()
	assert_array(FirePreview.why(guest, true)).is_empty()
	var menu: BattleActionMenu = auto_free(TestSupport.make_battle_menu(_net.client_arena, guest))
	add_child(menu)
	menu._fit_to(Vector2(1152.0, 648.0))
	menu.refresh()
	var label := menu._hold_row.preview()
	assert_bool(label.visible).is_true()
	assert_str(label.text).is_equal("fires: Ember Step, Gale Veil (mana 11)")
	assert_str(label.tooltip_text).is_empty()
	assert_str(TouchHold.status_suffix(guest, menu._selector, true)).is_equal(
		FirePreview.WHY_SEP + label.text
	)

	menu._selector.toggle_hold()
	menu.refresh()
	assert_str(label.text).is_equal(FirePreview.line(expected, true))
	assert_str(TouchHold.status_suffix(guest, menu._selector, true)).is_equal(
		FirePreview.WHY_SEP + label.text
	)


func test_events_mana_and_armed_order_refresh_the_snapshot_only_on_change() -> void:
	var joined := await _net.joined(self)
	var server := joined[0] as PlayerActor
	var guest := joined[1] as PlayerActor
	_grant(server, FIRST, "Ember Step", 4.0)
	_grant(server, SECOND, "Gale Veil", 7.0)
	await _net.pump_until(func() -> bool: return FirePreview.available(guest))
	assert_array(FirePreview.read(guest)["ids"]).is_empty()
	TestSupport.prime_dodge_burst(server)
	TestSupport.set_pools(server, 100.0, 100.0)
	await _wait_for_ids(guest, [FIRST, SECOND])

	TestSupport.set_pools(server, 100.0, 7.0)
	await _wait_for_ids(guest, [FIRST])
	assert_float(FirePreview.read(guest)["mana"]).is_equal(4.0)
	assert_str(server.last_skill_mana_gate_fail_id).is_empty()

	_net.server_arena.run_state.armed_hands[server.actor_id] = [SECOND, FIRST]
	await _wait_for_ids(guest, [SECOND])
	assert_float(FirePreview.read(guest)["mana"]).is_equal(7.0)
	assert_dict(FirePreview.read(guest)).is_equal(FirePreview.read(server))

	var previous := server.fire_preview
	TestSupport.set_pools(server, 100.0, 8.0)
	await _net.advance_frames(self, 3)
	assert_bool(is_same(server.fire_preview, previous)).is_true()
	EventSink.clear()
	await _wait_for_ids(guest, [])


func test_a_guest_ignores_another_bodys_snapshot() -> void:
	await _net.joined(self)
	var host := _net.server_arena.floor_spawner.spawn_player(1) as PlayerActor
	host.fire_preview = {"ids": [FIRST], "names": ["Ember Step"], "mana": 4.0}
	var replica := await _net.client_actor_when(
		host.actor_id, func(actor: PlayerActor) -> bool: return not actor.fire_preview.is_empty()
	)
	assert_object(replica).is_not_null()
	assert_bool(FirePreview.available(replica)).is_false()
	assert_array(FirePreview.read(replica)["ids"]).is_empty()
	(
		assert_str(TouchHold.status_suffix(replica as PlayerActor, InfusionSelector.new(), true))
		. is_empty()
	)


func _grant(actor: PlayerActor, id: String, skill_name: String, mana: float) -> void:
	var skill := TestSupport.make_effect_skill(
		[EffectSupport.range_effect(1.0)], {"id": id, "name": skill_name, "costs": {"mana": mana}}
	)
	assert_bool(SkillLedger.apply_grant(actor.actor_id, skill)).is_true()


func _wait_for_ids(guest: PlayerActor, ids: Array) -> void:
	await _net.pump_until(func() -> bool: return FirePreview.read(guest)["ids"] == ids)
	assert_array(FirePreview.read(guest)["ids"]).is_equal(ids)
