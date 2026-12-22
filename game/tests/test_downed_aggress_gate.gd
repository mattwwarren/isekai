extends GdUnitTestSuite

# Aggress needs a living downer (RFC 0015 D2, #987). The option is aimed back at
# whoever put the body on the floor; with nobody standing there it used to take
# its sacrifice and strike nothing. It is now refused on the authority, greyed on
# the panel and the touch surface, and counted out of D-DEATH's "any payable
# option" check, so a body whose only payable answer was aggress falls through to
# the ordinary death instead of being offered a panel with no answer.
#
# `TestSupport.down_player` names `enemy:downer` as the killer by default and
# adds no such enemy, so every case here that wants a living downer adds one.

const _DOWNER_ID := "enemy:downer"
const _GHOST_ID := "enemy:ghost"
const _AT_REACH := Vector2(30.0, 0.0)
const _SKILL_ID := "skill:tide"
const _KILLING_BLOW := 1.0e6

var _arena: Arena
var _player: PlayerActor
var _panel_frames: Array = []
var _recorder: LedgerSupport.PanelRecorder


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_panel_frames = []
	_recorder = LedgerSupport.PanelRecorder.new(_panel_frames)
	_recorder.attach()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	# Repeated downings of one body are orthogonal to what is under test, so the
	# downing-cost will roll must never fire and steal a panel (D-RATCHET).
	_player.downed_panel_params.downing_will_cost_base = 0.0
	_player.downed_panel_params.downing_will_cost_step = 0.0


func after_test() -> void:
	_recorder.detach()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## The resolver alone. Without a living downer aggress is unpayable by every
## source, and the other three paid options are untouched; leaving the argument
## out answers as it always did.
func test_the_resolver_refuses_aggress_without_a_downer_and_nothing_else() -> void:
	var params := DownedPanelParams.new()
	for source: String in DownedResolver.SOURCES:
		(
			assert_bool(
				DownedResolver.can_afford_source(
					DownedResolver.AGGRESS,
					source,
					TestSupport.ROOMY_CEILING,
					params,
					true,
					true,
					false
				)
			)
			. override_failure_message("aggress was payable by %s with no downer" % source)
			. is_false()
		)
		(
			assert_bool(
				DownedResolver.can_afford_source(
					DownedResolver.AGGRESS, source, TestSupport.ROOMY_CEILING, params, true, true
				)
			)
			. is_true()
		)
		(
			assert_bool(
				DownedResolver.can_afford_source(
					DownedResolver.AGGRESS,
					source,
					TestSupport.ROOMY_CEILING,
					params,
					true,
					true,
					true
				)
			)
			. is_true()
		)
		for option: String in [
			DownedResolver.STRUGGLE, DownedResolver.ESCAPE, DownedResolver.CALL_OUT
		]:
			(
				assert_bool(
					DownedResolver.can_afford_source(
						option, source, TestSupport.ROOMY_CEILING, params, true, true, false
					)
				)
				. is_true()
			)
	(
		assert_bool(
			DownedResolver.can_afford_any_source(
				DownedResolver.AGGRESS, TestSupport.ROOMY_CEILING, params, true, true, false
			)
		)
		. is_false()
	)


## `can_afford_any` is false when aggress was the only payable option and the
## downer is gone, and true while it lives.
func test_can_afford_any_drops_aggress_with_the_downer() -> void:
	var params := _only_aggress_payable_params()
	var ceiling := RunState.SCAR_FLOOR_HP
	assert_bool(DownedResolver.can_afford_any(ceiling, params, false, false)).is_true()
	assert_bool(DownedResolver.can_afford_any(ceiling, params, false, false, true)).is_true()
	assert_bool(DownedResolver.can_afford_any(ceiling, params, false, false, false)).is_false()


## AC1: with no living downer the request changes nothing, whoever would pay —
## no frame, no ceiling, scar or proficiency spent, and no draw from the seeded
## stream (`_downed_panel_attempts` is the roll's key).
func test_aggress_against_a_dead_downer_is_refused_for_every_payer() -> void:
	var downer := _add_downer()
	downer.hp = 0.0
	_assert_refused_for_every_payer(_DOWNER_ID)


func test_aggress_with_no_downer_named_is_refused_for_every_payer() -> void:
	_assert_refused_for_every_payer("")


func test_a_self_bleed_with_only_aggress_payable_dies_at_the_downing() -> void:
	_only_aggress_payable_params(_player.downed_panel_params)
	_player.hp_max = RunState.SCAR_FLOOR_HP
	_player.take_damage(_KILLING_BLOW, _player.actor_id)

	assert_bool(_player.is_dead).is_true()
	assert_bool(_player.is_downed).is_false()
	assert_array(_panel_frames).is_empty()


func test_aggress_against_a_self_bleed_is_refused_for_every_payer() -> void:
	_assert_refused_for_every_payer(_player.actor_id)


func test_aggress_against_an_id_not_in_the_arena_is_refused_for_every_payer() -> void:
	_assert_refused_for_every_payer(_GHOST_ID)


func test_aggress_against_a_downer_that_is_itself_downed_is_refused_for_every_payer() -> void:
	var other := _add_other_player()
	TestSupport.down_player(self, other, TestSupport.ROOMY_CEILING, _GHOST_ID)
	assert_bool(other.is_targetable()).is_false()
	_assert_refused_for_every_payer(other.actor_id)


## AC3: a living downer is exactly as before. A landed aggress spends its cost
## and hits the body that downed it.
func test_aggress_against_a_living_downer_is_unchanged() -> void:
	var params := _player.downed_panel_params
	params.aggress_chance = 1.0
	var downer := _add_downer()
	var downer_hp := downer.hp
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, _DOWNER_ID)

	_arena.turn_controller.request_downed_action(_player.actor_id, DownedResolver.AGGRESS)

	assert_float(_player.hp_max).is_equal_approx(
		TestSupport.ROOMY_CEILING - params.aggress_cost, 0.001
	)
	assert_int(_panel_frames.size()).is_equal(1)
	assert_float(downer.hp).is_equal_approx(downer_hp - params.aggress_damage, 0.001)
	assert_bool(_player.is_downed).is_true()


## AC2: a body whose only payable answer was aggress, and whose downer is
## already gone when it is downed, never sees a panel — it dies at once, down
## the ordinary path.
func test_a_body_left_only_aggress_and_no_downer_dies_at_the_downing() -> void:
	_only_aggress_payable_params(_player.downed_panel_params)
	var downer := _add_downer()
	downer.hp = 0.0

	_player.hp_max = RunState.SCAR_FLOOR_HP
	_player.take_damage(_KILLING_BLOW, _DOWNER_ID)

	assert_bool(_player.is_dead).is_true()
	assert_bool(_player.is_downed).is_false()
	assert_array(_panel_frames).is_empty()


## The same body with its downer alive is offered the panel on aggress alone.
func test_a_body_left_only_aggress_stays_downed_while_its_downer_lives() -> void:
	_only_aggress_payable_params(_player.downed_panel_params)
	_add_downer()

	_player.hp_max = RunState.SCAR_FLOOR_HP
	_player.take_damage(_KILLING_BLOW, _DOWNER_ID)

	assert_bool(_player.is_downed).is_true()
	assert_bool(_player.is_dead).is_false()


## A scar still pays for the three options the ceiling cannot, so a dead downer
## does not end a body that has one to give.
func test_a_scar_keeps_a_body_with_no_downer_downed() -> void:
	_only_aggress_payable_params(_player.downed_panel_params)
	var downer := _add_downer()
	downer.hp = 0.0

	_player.hp_max = RunState.SCAR_FLOOR_HP + RunState.SCAR_HP_CUT
	_player.take_damage(_KILLING_BLOW, _DOWNER_ID)

	assert_bool(_player.is_downed).is_true()
	assert_bool(_player.is_dead).is_false()


## The landing aggress kills its downer and leaves nothing else payable: the
## spend's frame is the last one, and the body then dies.
func test_an_aggress_that_kills_the_downer_ends_a_body_with_nothing_else_to_pay() -> void:
	var params := _only_aggress_payable_params(_player.downed_panel_params)
	params.aggress_chance = 1.0
	# Pinned so the default stand odds (D-STAND) cannot stand the body here: this
	# case asserts the body dies once nothing else is payable.
	params.aggress_stand_chance = 0.0
	var downer := _add_downer()
	downer.hp = 1.0
	_player.hp_max = RunState.SCAR_FLOOR_HP
	_player.take_damage(_KILLING_BLOW, _DOWNER_ID)
	assert_bool(_player.is_downed).is_true()

	_arena.turn_controller.request_downed_action(_player.actor_id, DownedResolver.AGGRESS)

	assert_float(downer.hp).is_equal(0.0)
	assert_int(_panel_frames.size()).is_equal(1)
	assert_str(str(_panel_frames[-1]["option"])).is_equal(DownedResolver.AGGRESS)
	assert_bool(_player.is_dead).is_true()
	assert_bool(_player.is_downed).is_false()


## A downer that dies while the body is already down is a change the downing
## and the spends never see, so the authority's sweep re-checks it.
func test_a_downer_dying_mid_panel_ends_a_body_left_only_aggress() -> void:
	_only_aggress_payable_params(_player.downed_panel_params)
	var downer := _add_downer()
	_player.hp_max = RunState.SCAR_FLOOR_HP
	_player.take_damage(_KILLING_BLOW, _DOWNER_ID)
	assert_bool(_player.is_downed).is_true()

	downer.hp = 0.0
	_arena.game_over._sweep_downed_without_downer()

	assert_bool(_player.is_dead).is_true()
	assert_array(_panel_frames).is_empty()
	# Idempotent: a body already gone is not visited again.
	_arena.game_over._sweep_downed_without_downer()
	assert_bool(_player.is_dead).is_true()
	assert_array(_panel_frames).is_empty()


## Where another option is still payable the body stays downed, and aggress is
## refused rather than taken for nothing.
func test_a_downer_dying_mid_panel_leaves_a_body_with_other_options_downed() -> void:
	var downer := _add_downer()
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, _DOWNER_ID)
	downer.hp = 0.0

	_arena.game_over._sweep_downed_without_downer()
	_arena.game_over._sweep_downed_without_downer()
	_arena.turn_controller.request_downed_action(_player.actor_id, DownedResolver.AGGRESS)

	assert_bool(_player.is_downed).is_true()
	assert_bool(_player.is_dead).is_false()
	assert_float(_player.hp_max).is_equal_approx(TestSupport.ROOMY_CEILING, 0.001)
	assert_array(_panel_frames).is_empty()


## A player downer that is only downed or idle-protected is a transient state:
## aggress is refused while it lasts, but the sweep must not end the victim.
func test_the_sweep_never_ends_a_body_over_a_transient_player_downer() -> void:
	_only_aggress_payable_params(_player.downed_panel_params)
	var other := _add_other_player()
	_player.hp_max = RunState.SCAR_FLOOR_HP
	_player.take_damage(_KILLING_BLOW, other.actor_id)
	assert_bool(_player.is_downed).is_true()

	other.turn_idle_protected = true
	_arena.game_over._sweep_downed_without_downer()
	assert_bool(_player.is_downed).is_true()
	assert_bool(GameOverFlow.living_downer(_player) == null).is_true()
	_arena.turn_controller.request_downed_action(_player.actor_id, DownedResolver.AGGRESS)
	assert_array(_panel_frames).is_empty()

	other.turn_idle_protected = false
	TestSupport.down_player(self, other, TestSupport.ROOMY_CEILING, _GHOST_ID)
	_arena.game_over._sweep_downed_without_downer()
	assert_bool(_player.is_downed).is_true()
	assert_bool(_player.is_dead).is_false()
	assert_bool(GameOverFlow.living_downer(_player) == null).is_true()

	# Once the downer is up again aggress is offered again.
	other.is_downed = false
	other.hp = other.hp_max
	assert_bool(GameOverFlow.living_downer(_player) == other).is_true()


## The panel and the touch surface grey aggress and only aggress; the button
## stays where it is so every number key keeps its option (D-INPUT).
func test_the_panel_and_touch_surface_grey_aggress_without_a_living_downer() -> void:
	var downer := _add_downer()
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, _DOWNER_ID)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	var controls: TouchControls = auto_free(TouchControls.new())
	add_child(controls)
	controls.size = Vector2(1152.0, 648.0)
	controls.player = _player
	assert_bool(panel.button_for(DownedResolver.AGGRESS).disabled).is_false()
	assert_bool(controls._downed_option_payable(DownedResolver.AGGRESS)).is_true()

	downer.hp = 0.0
	panel._process(0.0)

	assert_bool(panel.button_for(DownedResolver.AGGRESS).visible).is_true()
	assert_bool(panel.button_for(DownedResolver.AGGRESS).disabled).is_true()
	assert_bool(controls._downed_option_payable(DownedResolver.AGGRESS)).is_false()
	for option: String in ["struggle", "escape", "call_out"]:
		assert_bool(panel.button_for(option).disabled).is_false()
		assert_bool(controls._downed_option_payable(option)).is_true()


## D-AUTH: the client's panel decides from replicated state. `downed_by`
## replicates on change, and the downer's own hp already does, so a remote
## client enables aggress while the downer lives and greys it once it falls.
func test_a_remote_clients_panel_follows_the_downers_replicated_state() -> void:
	var net := NetLoopback.new(get_tree())
	var doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
	doc["events"] = []
	if not await net.build_after_connect(doc):
		net.teardown()
		fail("NetLoopback never connected")
		return
	var peer_id := net.client_api.get_unique_id()
	var server_body := net.server_arena.actor_for_peer(peer_id) as PlayerActor
	var server_downer := net.server_arena.actor_for_id(TestSupport.ROOM_ONE_HOSTILE_ID)
	assert_object(server_body).is_not_null()
	assert_object(server_downer).is_not_null()
	if server_body == null or server_downer == null:
		net.teardown()
		return
	server_body.downed_panel_params.downing_will_cost_base = 0.0
	server_body.downed_panel_params.downing_will_cost_step = 0.0
	server_body.hp_max = TestSupport.ROOMY_CEILING
	server_body.hp = TestSupport.ROOMY_CEILING
	server_body.take_damage(_KILLING_BLOW, server_downer.actor_id)
	assert_bool(server_body.is_downed).is_true()

	var client_body := (
		await net.client_actor_when(
			server_body.actor_id,
			func(actor: Actor) -> bool: return actor.is_downed and actor.downed_by != ""
		)
		as PlayerActor
	)
	assert_object(client_body).is_not_null()
	if client_body == null:
		net.teardown()
		return
	assert_str(client_body.downed_by).is_equal(server_downer.actor_id)
	var panel := client_body.screens.downed_panel()
	panel._process(0.0)
	assert_bool(panel.button_for(DownedResolver.AGGRESS).disabled).is_false()

	# By id, and with neither copy's fade running: a slow frame would otherwise free
	# the corpse before the client's hp has been read.
	var downer_id := server_downer.actor_id
	server_downer.set_process(false)
	net.client_arena.actor_for_id(downer_id).set_process(false)
	server_downer.hp = 0.0
	var client_sees_it_fallen := func() -> bool:
		var seen := net.client_arena.actor_for_id(downer_id)
		return seen != null and seen.hp <= 0.0
	await net.pump_until(client_sees_it_fallen)
	assert_bool(client_sees_it_fallen.call()).is_true()
	panel._process(0.0)

	assert_bool(panel.button_for(DownedResolver.AGGRESS).disabled).is_true()
	assert_bool(panel.button_for("struggle").disabled).is_false()
	net.teardown()


## Costs that leave aggress the only paid option a body at the scar floor can
## still cover: it has no scar to give and holds no skill.
func _only_aggress_payable_params(params: DownedPanelParams = null) -> DownedPanelParams:
	if params == null:
		params = DownedPanelParams.new()
	params.struggle_cost = 50.0
	params.escape_cost = 50.0
	params.call_out_cost = 50.0
	params.aggress_cost = 10.0
	return params


func _add_downer() -> EnemySquare:
	return auto_free(TestSupport.add_enemy_to_arena(_arena, _DOWNER_ID, _AT_REACH))


func _add_other_player() -> PlayerActor:
	var other: PlayerActor = auto_free(TestSupport.make_player("player:other"))
	_arena.actors.add_child(other, true)
	other.global_position = Vector2(60.0, 0.0)
	return other


## Downs the body by `killer_id` once per payer — the ceiling, a scar, a skill —
## asks for aggress, and asserts nothing was spent, rolled or reported.
func _assert_refused_for_every_payer(killer_id: String) -> void:
	LedgerSupport.grant_skill(self, _player.actor_id, _SKILL_ID, 30.0)
	for paid: Array in [
		[ContractLinkChecks.PAID_WITH_DEFAULT, ""],
		[ContractLinkChecks.PAID_WITH_SCAR, ""],
		[ContractLinkChecks.PAID_WITH_SKILL, _SKILL_ID],
	]:
		TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, killer_id)
		var scars := _arena.run_state.scars
		var attempts := _player._downed_panel_attempts
		var proficiency := LedgerSupport.proficiency_of(_player.actor_id, _SKILL_ID)
		var frames := _panel_frames.size()

		_arena.turn_controller.request_downed_action(
			_player.actor_id, DownedResolver.AGGRESS, str(paid[0]), str(paid[1])
		)

		var why := "aggress paid by %s against '%s'" % [paid[0], killer_id]
		assert_int(_panel_frames.size()).override_failure_message(why).is_equal(frames)
		assert_float(_player.hp_max).override_failure_message(why).is_equal_approx(
			TestSupport.ROOMY_CEILING, 0.001
		)
		assert_int(_arena.run_state.scars).override_failure_message(why).is_equal(scars)
		assert_float(LedgerSupport.proficiency_of(_player.actor_id, _SKILL_ID)).is_equal_approx(
			proficiency, 0.001
		)
		assert_int(_player._downed_panel_attempts).override_failure_message(why).is_equal(attempts)
		assert_bool(_player.is_downed).override_failure_message(why).is_true()
