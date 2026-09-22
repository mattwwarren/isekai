extends GdUnitTestSuite

# Death, the corpse it leaves, and the decay debt it opens (RFC 0001 D-DEATH).
#
# The oracle half is never stood up here, matching `test_floor_loader.gd`'s own
# split: the offline sandbox is the ordinary configuration, so the death flow is
# driven end to end with no oracle at all, and the decay *screen* is driven
# directly with a golden `DecayDebt` fixture rather than through HTTP.

## Godot's Area2D overlap detection (and the `body_entered`/`body_exited`
## signals it drives) lags a real position change by a few physics ticks under
## the headless runner, not one -- a single `physics_frame`/`process_frame`
## pair is what `_finish_death()` needs for its own deadline-driven respawn,
## but a test that teleports a player onto or off a trigger's tile and then
## waits on the resulting signal needs several ticks of room for the broadphase
## to catch up (#96).
const _SETTLE_PHYSICS_TICKS := 5

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_arena.floor_loader.load_floor(0)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_death_drops_a_body_holding_the_carried_currency() -> void:
	_player.carried_currency = 42
	_player.global_position = Vector2(120.0, -40.0)

	_arena.game_over.handle_death(_player)

	assert_bool(_player.is_dead).is_true()
	(
		assert_int(_player.carried_currency)
		. override_failure_message("the currency stayed on the body that died with it")
		. is_equal(0)
	)
	var corpse := _arena.corpse_ledger.recoverable_body(_player.actor_id)
	assert_bool(corpse != null).override_failure_message("no body was dropped").is_true()
	if corpse == null:
		return
	assert_int(corpse.currency).is_equal(42)
	assert_vector(corpse.global_position).is_equal_approx(Vector2(120.0, -40.0), Vector2.ONE)


## The dropped corpse has to actually be seen at the death spot (#85) -- a
## flattened rect standing in for the fallen body, with what it is carrying
## shown above it, not an invisible trigger box.
func test_a_dropped_body_draws_a_flattened_rect_with_the_currency_above_it() -> void:
	_player.carried_currency = 42
	_arena.game_over.handle_death(_player)

	var corpse := _arena.corpse_ledger.recoverable_body(_player.actor_id)
	assert_bool(corpse != null).override_failure_message("no body was dropped").is_true()
	if corpse == null:
		return

	var fill := corpse.get_node_or_null("Fill") as ColorRect
	assert_bool(fill != null).override_failure_message("the body drew no fill rect").is_true()
	if fill == null:
		return
	(
		assert_bool(fill.size.x < Arena.TILE_PX and fill.size.y < Arena.TILE_PX)
		. override_failure_message("the fill was not flattened smaller than the trigger box")
		. is_true()
	)
	(
		assert_bool(
			(
				fill.color.r < PlayerActor.COLOR_PLAYER.r
				and fill.color.g < PlayerActor.COLOR_PLAYER.g
				and fill.color.b < PlayerActor.COLOR_PLAYER.b
			)
		)
		. override_failure_message("the corpse's colour was not muted from the living player's")
		. is_true()
	)

	var label := corpse.get_node_or_null("CurrencyLabel") as Label
	assert_bool(label != null).override_failure_message("the body drew no currency label").is_true()
	if label == null:
		return
	assert_str(label.text).is_equal("42")


## Only this player's latest death is recoverable: a second corpse of their own
## would let them bank two runs' currency by dying carefully. (A different
## player's own pending body is a separate case -- see
## `test_two_players_deaths_do_not_free_each_others_bodies` below.)
func test_a_second_death_replaces_the_first_body() -> void:
	_player.carried_currency = 10
	_arena.game_over.handle_death(_player)
	await _finish_death()

	_player.carried_currency = 25
	_player.global_position = Vector2(80.0, 0.0)
	_arena.game_over.handle_death(_player)
	await get_tree().process_frame

	var corpses := _corpses()
	assert_int(corpses.size()).is_equal(1)
	if corpses.is_empty():
		return
	assert_int((corpses[0] as Body).currency).is_equal(25)


## Two players dying in the same fight is an already-tested configuration
## (`test_two_simultaneous_cross_floor_warps_both_land_on_the_checkpoint`); the
## corpses they leave must be just as independent -- the second player's death
## must not free the first's still-unrecovered body (#17 cycle 3 MUST_FIX 2).
##
## Both players die wherever `before_test` (`_player`, the entry room) and
## construction (`other`, its scene default) leave them -- the overlap-gated
## leave/re-enter rule in `Body.touch()` (#96), not spatial separation, is what
## keeps this test honest about the cross-player bug it actually targets, so
## neither player needs repositioning to tell that apart from a respawn
## recovering its own just-dropped corpse.
func test_two_players_deaths_do_not_free_each_others_bodies() -> void:
	var other: PlayerActor = auto_free(TestSupport.make_player("player:other"))
	_arena.actors.add_child(other, true)

	_player.carried_currency = 12
	_arena.game_over.handle_death(_player)
	await _finish_death()

	other.carried_currency = 33
	_arena.game_over.handle_death(other)
	await get_tree().process_frame

	var mine := _arena.corpse_ledger.recoverable_body(_player.actor_id)
	var theirs := _arena.corpse_ledger.recoverable_body(other.actor_id)
	(
		assert_bool(mine != null)
		. override_failure_message(
			"the second player's death freed the first player's still-pending body"
		)
		. is_true()
	)
	(
		assert_bool(theirs != null)
		. override_failure_message("the second player's own body was not dropped")
		. is_true()
	)
	if mine == null or theirs == null:
		return
	assert_int(mine.currency).is_equal(12)
	assert_int(theirs.currency).is_equal(33)
	assert_int(_corpses().size()).is_equal(2)


## Walking up to someone else's body is a no-op, not a theft: it must not
## credit currency to the toucher, nor free the body its actual owner still
## needs to recover (#17 cycle 3 MUST_FIX 2).
func test_touching_someone_elses_body_does_not_steal_it() -> void:
	var other: PlayerActor = auto_free(TestSupport.make_player("player:other"))
	_arena.actors.add_child(other, true)

	_player.carried_currency = 50
	_arena.game_over.handle_death(_player)
	var corpse := _arena.corpse_ledger.recoverable_body(_player.actor_id)
	assert_bool(corpse != null).is_true()
	if corpse == null:
		return

	assert_bool(corpse.touch(other)).is_false()

	assert_int(other.carried_currency).is_equal(0)
	var still_there := _arena.corpse_ledger.recoverable_body(_player.actor_id)
	(
		assert_bool(still_there != null)
		. override_failure_message("the body was freed by a non-owner's touch")
		. is_true()
	)
	if still_there == null:
		return
	assert_int(still_there.currency).is_equal(50)


## The delay is the whole point of the beat: dying and standing back up in the
## same call would read as a stumble rather than a death.
func test_the_warp_home_waits_out_the_death_delay() -> void:
	var checkpoint := _checkpoint()
	checkpoint.touch(_player)
	_player.global_position = Vector2(300.0, 100.0)
	var died_at := _player.global_position
	_player.hp = 0.0
	_player.will = 10.0

	_arena.game_over.handle_death(_player)

	assert_bool(_player.is_dead).is_true()
	(
		assert_vector(_player.global_position)
		. override_failure_message("the warp home skipped the death delay")
		. is_equal_approx(died_at, Vector2.ONE)
	)

	# Back-dating the deadline beats waiting out a real 1.5s, the same idiom the
	# hit-stop suite uses: what is under test is "now >= deadline", not 1500ms.
	await _finish_death()

	assert_bool(_player.is_dead).is_false()
	assert_vector(_player.global_position).is_equal_approx(checkpoint.global_position, Vector2.ONE)
	assert_float(_player.hp).is_equal_approx(_player.hp_max, 0.01)
	assert_float(_player.will).is_equal_approx(_player.will_max, 0.01)
	assert_float(_player.mana_component.percent()).is_equal_approx(100.0, 0.01)


## Death is one of the two things that clear exhaustion (D-EXHAUST); meditation,
## the other, is B5's. A body that came back still carrying the spiral that
## killed it would respawn already losing.
func test_death_clears_exhaustion_beside_mana() -> void:
	_player.exhaustion_component.current = 64.0
	_player.hp = 0.0

	_arena.game_over.handle_death(_player)
	await _finish_death()

	(
		assert_float(_player.exhaustion_component.current)
		. override_failure_message("the death reset clears the pool that was killing you")
		. is_equal_approx(0.0, 0.01)
	)


func test_a_death_before_any_checkpoint_sends_the_player_to_the_entry_room() -> void:
	_player.global_position = Vector2(300.0, 200.0)

	_arena.game_over.handle_death(_player)
	await _finish_death()

	assert_vector(_player.global_position).is_equal_approx(
		_arena.floor_state.entry_room_center(), Vector2.ONE
	)


## Dying deep sends you back across floors, and the corpse waits where it fell.
func test_dying_on_a_deeper_floor_warps_back_to_the_last_checkpoint() -> void:
	_checkpoint().touch(_player)
	_arena.floor_loader.load_floor(1)
	assert_int(_arena.floor_index).is_equal(1)
	_player.carried_currency = 30
	_player.global_position = Vector2(200.0, 60.0)

	_arena.game_over.handle_death(_player)
	await _finish_death()

	assert_int(_arena.floor_index).is_equal(0)
	assert_vector(_player.global_position).is_equal_approx(
		_checkpoint().global_position, Vector2.ONE
	)

	_arena.floor_loader.load_floor(1)
	var corpses := _corpses()
	assert_bool(corpses.size() == 1).override_failure_message("the body did not survive").is_true()
	if corpses.is_empty():
		return
	assert_int((corpses[0] as Body).currency).is_equal(30)
	await _retire_floors()


## Two players falling in the same fight both call `warp_to` against the same
## checkpoint before either cross-floor load has resolved -- the offline
## sandbox's own local load is synchronous and would collapse this race by
## itself, so the loader is pointed at an address nothing answers first, the
## same trick `test_floor_loader.gd`'s `UNREACHABLE_ORACLE` uses, leaving both
## requests genuinely in flight. `_pending_respawn` has to hold both waiting
## players, not just whichever called `warp_to` last.
func test_two_simultaneous_cross_floor_warps_both_land_on_the_checkpoint() -> void:
	_arena.floor_loader.configure("http://127.0.0.1:1", GameBootstrap.DEFAULT_WORLD_ID, "")
	var other: PlayerActor = auto_free(TestSupport.make_player("player:other"))
	_arena.actors.add_child(other, true)

	var doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 1)
	var key := FloorState.checkpoint_key(1, String(doc["checkpoint"]))
	_arena.floor_state.visited_checkpoints[key] = true

	assert_bool(_arena.warp_to(key, _player)).is_true()
	assert_bool(_arena.warp_to(key, other)).is_true()

	# Neither request above ever answers; this is what finally resolving one
	# looks like, the same `FloorLoader.floor_loaded` -> `Arena.build_floor`
	# hop a real reply takes.
	_arena.build_floor(doc)

	assert_int(_arena.floor_index).is_equal(1)
	var checkpoint := _checkpoint()
	(
		assert_vector(_player.global_position)
		. override_failure_message("the first player to warp was left at the entry room")
		. is_equal_approx(checkpoint.global_position, Vector2.ONE)
	)
	(
		assert_vector(other.global_position)
		. override_failure_message("the second player to warp was left at the entry room")
		. is_equal_approx(checkpoint.global_position, Vector2.ONE)
	)
	await _retire_floors()


func test_a_hollow_killed_before_a_death_stays_dead_across_the_rebuild() -> void:
	_checkpoint().touch(_player)
	_arena.floor_loader.load_floor(1)
	var victim := _a_hollow()
	assert_bool(victim != null).override_failure_message("floor 1 spawned no hollows").is_true()
	if victim == null:
		return
	var victim_id := victim.actor_id
	victim.take_damage(victim.hp_max * 2.0)
	TestSupport.fall_through_downed(_arena)

	_arena.game_over.handle_death(_player)
	await _finish_death()
	_arena.floor_loader.load_floor(1)

	var ids := _hollow_ids()
	assert_int(ids.size()).override_failure_message("the whole roster went missing").is_greater(0)
	(
		assert_array(ids)
		. override_failure_message("a hollow already killed was spawned again")
		. not_contains([victim_id])
	)
	await _retire_floors()


## A dead player cannot touch their own way back to what they just dropped
## before the warp home has even happened (#85) -- the whole point of the
## delay is that recovery costs the walk back, not the death itself.
func test_a_dead_owner_cannot_recover_its_own_body_during_the_death_delay() -> void:
	_player.carried_currency = 20
	_arena.game_over.handle_death(_player)

	var corpse := _arena.corpse_ledger.recoverable_body(_player.actor_id)
	assert_bool(corpse != null).is_true()
	if corpse == null:
		return

	assert_bool(corpse.touch(_player)).is_false()

	assert_int(_player.carried_currency).is_equal(0)
	(
		assert_bool(_arena.corpse_ledger.recoverable_body(_player.actor_id) != null)
		. override_failure_message("the body was freed by the still-dead owner's touch")
		. is_true()
	)


## Respawning with no checkpoint visited lands `_player` back at the entry
## room center -- exactly where its own corpse sits, since `_player` never
## moves off it before dying -- so the respawn's own teleport can land back on
## the body it just dropped. Recovery needs the owner to actually leave and
## come back, not just wake up on top of it (#96).
func test_respawning_onto_your_own_corpse_does_not_recover_it() -> void:
	_player.carried_currency = 15
	_arena.game_over.handle_death(_player)
	await _finish_death()

	var corpse := _arena.corpse_ledger.recoverable_body(_player.actor_id)
	assert_bool(corpse != null).is_true()
	if corpse == null:
		return

	assert_bool(corpse.touch(_player)).is_false()

	assert_int(_player.carried_currency).is_equal(0)
	(
		assert_bool(_arena.corpse_ledger.recoverable_body(_player.actor_id) != null)
		. override_failure_message("the respawn's own landing recovered the body for free")
		. is_true()
	)


## Leaving the tile and walking back is what actually earns a recovery once a
## respawn has landed on the owner's own corpse (#96) -- the exit clears the
## gate `test_respawning_onto_your_own_corpse_does_not_recover_it` proves is
## still shut on arrival, and the walk back in is a real Area2D `body_entered`
## this time, driven by moving the player and awaiting physics frames, not a
## direct `touch()` call.
func test_leaving_and_returning_to_your_own_corpse_recovers_it() -> void:
	_player.carried_currency = 15
	_arena.game_over.handle_death(_player)
	await _finish_death()

	var corpse := _arena.corpse_ledger.recoverable_body(_player.actor_id)
	assert_bool(corpse != null).is_true()
	if corpse == null:
		return

	_player.global_position += Vector2(Arena.TILE_PX * 2.0, 0.0)
	await _settle_physics()

	_player.global_position = corpse.global_position
	await _settle_physics()

	(
		assert_bool(_arena.corpse_ledger.recoverable_body(_player.actor_id) == null)
		. override_failure_message("leaving and returning did not recover the body")
		. is_true()
	)
	assert_int(_player.carried_currency).is_equal(15)


## A death after a checkpoint respawns the owner back at the checkpoint, not on
## the corpse it just dropped elsewhere -- so `mark_respawned`'s overlap check
## comes up empty and the leave/re-enter gate
## `test_leaving_and_returning_to_your_own_corpse_recovers_it` exercises never
## engages. Walking onto a distant corpse like this one has to recover on the
## first contact, no leave/re-enter cycle needed (#96).
func test_recovering_your_own_corpse_from_a_distant_respawn_needs_no_leave_and_return() -> void:
	_checkpoint().touch(_player)
	_player.carried_currency = 18
	_player.global_position = Vector2(200.0, 60.0)

	_arena.game_over.handle_death(_player)
	await _finish_death()

	var corpse := _arena.corpse_ledger.recoverable_body(_player.actor_id)
	assert_bool(corpse != null).is_true()
	if corpse == null:
		return

	_player.global_position = corpse.global_position
	await _settle_physics()

	(
		assert_bool(_arena.corpse_ledger.recoverable_body(_player.actor_id) == null)
		. override_failure_message("the distant respawn's first walk-in did not recover the body")
		. is_true()
	)
	assert_int(_player.carried_currency).is_equal(18)


## Recovery is unconditional once the owner is alive and at least one physics
## frame past their own respawn -- the death delay and the same-frame respawn
## guard are what gate it, not an unconditional walk-up (#85).
func test_touching_the_body_returns_the_currency_it_holds() -> void:
	# Respawning without a visited checkpoint lands back in the entry room -- the
	# same spot the corpse is dropped in when `_player` never moves -- and a
	# player still standing on it keeps re-triggering `Body`'s own `body_entered`
	# once the tick gate opens, recovering it before this test's own deliberate
	# `touch()` call gets a turn. Visiting the checkpoint first sends the respawn
	# somewhere else, so only the explicit call below recovers it.
	_checkpoint().touch(_player)
	_player.carried_currency = 17
	_player.global_position = Vector2(200.0, 60.0)
	_arena.game_over.handle_death(_player)
	await _finish_death()
	# `_finish_death()`'s own comment: `physics_frame` fires *before* the step, so
	# a lone await resumes ahead of `Arena._physics_process` -- pairing it with
	# `process_frame` is what actually carries one further completed physics step
	# past the respawn tick `_finish_death()` already landed.
	await get_tree().physics_frame
	await get_tree().process_frame
	var corpse := _arena.corpse_ledger.recoverable_body(_player.actor_id)
	assert_bool(corpse != null).is_true()
	if corpse == null:
		return

	assert_bool(corpse.touch(_player)).is_true()

	assert_int(_player.carried_currency).is_equal(17)
	assert_bool(_arena.corpse_ledger.recoverable_body(_player.actor_id) == null).is_true()


## The acceptance criterion's own coherent sequence -- a death, a distribution,
## and a corpse recovery, chained together rather than exercised in three
## unrelated tests the way the rest of this suite splits them. The offline
## sandbox never gets a debt of its own (`decay_client` skips every call with no
## oracle configured, per `test_a_death_with_no_oracle_still_sends_the_player_home`
## above), so a `decay_debt` fixture stands in for the oracle's answer, the same
## fixture `test_the_decay_screen_accepts_only_a_distribution_that_matches_the_debt`
## uses -- addressed to this test's own player rather than its fixture actor id,
## so the distribution that comes back is one this death could plausibly have
## produced.
func test_a_death_a_distribution_and_a_corpse_recovery_chain_together() -> void:
	_checkpoint().touch(_player)
	_player.carried_currency = 40
	_player.global_position = Vector2(150.0, -20.0)

	_arena.game_over.handle_death(_player)
	await _finish_death()

	var corpse := _arena.corpse_ledger.recoverable_body(_player.actor_id)
	assert_bool(corpse != null).override_failure_message("no body was dropped").is_true()
	if corpse == null:
		return
	assert_int(corpse.currency).is_equal(40)

	var screen := _screen()
	var debt := _debt_fixture("01_basic.json")
	debt["actor"] = _player.actor_id
	screen.open_with_debt(debt)
	screen.set_allocation("skill:answering-step", 22.0)
	screen.set_allocation("skill:second-wind", 6.0)
	assert_bool(screen.can_accept()).is_true()
	var distribution := screen.accept()
	assert_array(ContractLoader.validate("decay_distribution", distribution)).is_empty()
	assert_str(String(distribution["actor"])).is_equal(_player.actor_id)

	assert_bool(_arena.corpse_ledger.recover_body(_player, corpse)).is_true()
	assert_int(_player.carried_currency).is_equal(40)
	(
		assert_bool(_arena.corpse_ledger.recoverable_body(_player.actor_id) == null)
		. override_failure_message("the corpse survived its own recovery")
		. is_true()
	)


## `submit_decay` is `any_peer`, so any client can address it against a node
## that is not theirs; the handler itself has to refuse a distribution naming
## someone else's actor rather than trust the caller (D-AUTH, #17 cycle 3
## MUST_FIX 1). `arena.decay_client.unconfigured_skips` is the same offline-mode
## counter `test_a_death_with_no_oracle_still_sends_the_player_home` uses -- it
## only advances when `send_distribution` is actually reached, which is exactly
## what a rejected call must not do.
func test_submit_decay_is_a_noop_when_the_distribution_names_a_different_actor() -> void:
	var before := _arena.decay_client.unconfigured_skips

	_player.submit_decay({"actor": "player:someone-else", "reset": true})

	(
		assert_int(_arena.decay_client.unconfigured_skips)
		. override_failure_message("a forged distribution for another actor was forwarded")
		. is_equal(before)
	)


## The companion case to the test above: a distribution that genuinely names
## this player is still forwarded -- the ownership check must not have turned
## into a blanket refusal.
func test_submit_decay_forwards_the_players_own_distribution() -> void:
	var before := _arena.decay_client.unconfigured_skips

	_player.submit_decay({"actor": _player.actor_id, "reset": true})

	(
		assert_int(_arena.decay_client.unconfigured_skips)
		. override_failure_message("a legitimate distribution for this player was not forwarded")
		. is_equal(before + 1)
	)


func test_the_decay_screen_accepts_only_a_distribution_that_matches_the_debt() -> void:
	var screen := _screen()
	screen.open_with_debt(_debt_fixture("01_basic.json"))

	assert_bool(screen.can_accept()).is_false()
	screen.set_allocation("skill:answering-step", 22.0)
	(
		assert_bool(screen.can_accept())
		. override_failure_message("a distribution short of the debt was accepted")
		. is_false()
	)
	screen.set_allocation("skill:second-wind", 6.0)
	assert_bool(screen.can_accept()).is_true()

	var doc := screen.accept()
	assert_array(ContractLoader.validate("decay_distribution", doc)).is_empty()
	assert_str(String(doc["actor"])).is_equal("player:1")
	var shares: Dictionary = doc["distribution"]
	assert_float(float(shares["skill:answering-step"])).is_equal_approx(22.0, 0.001)
	assert_float(float(shares["skill:second-wind"])).is_equal_approx(6.0, 0.001)


## The real scene wraps `DecayScreen` under a `CanvasLayer` (`DecayLayer`), not
## directly under the viewport the way `_screen()` adds it for every other
## test here. `set_anchors_preset` alone only sets anchor ratios -- it never
## resolves them into offsets, so a screen added straight to the test suite's
## own already-sized Control root happened to read as full-rect by accident,
## while the same screen under a `CanvasLayer` stayed sized (0, 0) and never
## dimmed anything (#84 review cycle 2 operator capture).
func test_the_screen_fills_the_viewport_when_opened_under_its_canvas_layer() -> void:
	var layer := CanvasLayer.new()
	add_child(auto_free(layer))
	var screen: DecayScreen = DecayScreen.new()
	layer.add_child(auto_free(screen))

	screen.open_with_debt(_debt_fixture("01_basic.json"))
	await get_tree().process_frame

	var viewport_rect := get_viewport().get_visible_rect()
	(
		assert_vector(screen.get_global_rect().size)
		. override_failure_message("the screen never resolved to the viewport's size")
		. is_equal(viewport_rect.size)
	)

	var backdrop := screen.get_node("Backdrop") as ColorRect
	(
		assert_vector(backdrop.get_global_rect().size)
		. override_failure_message("the backdrop never resolved to the viewport's size")
		. is_equal(viewport_rect.size)
	)


## `accept()` never submits a reset (R1) -- an empty-skills debt can only be
## answered by arming the reset gesture and confirming it with a second press
## within its own window, the same commit path `_commit()` gives every other
## distribution.
func test_a_debt_with_no_skills_can_only_be_answered_by_a_reset() -> void:
	var screen := _screen()
	screen.open_with_debt(_debt_fixture("02_no_skills.json"))
	var captured: Array = []
	screen.distribution_ready.connect(func(doc: Dictionary) -> void: captured.append(doc))

	screen.request_reset()
	assert_bool(screen.is_reset_armed()).is_true()
	screen.request_reset()

	assert_int(captured.size()).is_equal(1)
	var doc: Dictionary = captured[0]
	assert_array(ContractLoader.validate("decay_distribution", doc)).is_empty()
	assert_bool(bool(doc["reset"])).is_true()
	(
		assert_bool(doc.has("distribution"))
		. override_failure_message("a reset must not carry a distribution as well")
		. is_false()
	)
	(
		assert_bool(screen.visible)
		. override_failure_message("the commit left the screen open")
		. is_false()
	)


func test_reset_arm_disarms_itself_after_the_confirm_window() -> void:
	var screen := _screen()
	screen.open_with_debt(_debt_fixture("01_basic.json"))

	screen.request_reset()
	assert_bool(screen.is_reset_armed()).is_true()

	screen.reset_armed_until_ms = Time.get_ticks_msec() - 1
	await get_tree().process_frame

	(
		assert_bool(screen.is_reset_armed())
		. override_failure_message("reset stayed armed past its own confirm window")
		. is_false()
	)


## Assigning a share mid-arm is the player changing their mind about the whole-
## tree reset -- a second press right after must not read as the confirm the
## player never gave.
func test_adjusting_an_allocation_disarms_a_pending_reset() -> void:
	var screen := _screen()
	screen.open_with_debt(_debt_fixture("01_basic.json"))

	screen.request_reset()
	assert_bool(screen.is_reset_armed()).is_true()
	screen.set_allocation("skill:answering-step", 5.0)

	(
		assert_bool(screen.is_reset_armed())
		. override_failure_message("assigning a share left the reset armed")
		. is_false()
	)


func test_accept_refuses_a_distribution_while_reset_is_armed() -> void:
	var screen := _screen()
	screen.open_with_debt(_debt_fixture("01_basic.json"))
	screen.set_allocation("skill:answering-step", 22.0)
	screen.set_allocation("skill:second-wind", 6.0)
	assert_bool(screen.can_accept()).is_true()

	screen.request_reset()

	(
		assert_bool(screen.can_accept())
		. override_failure_message("accept stayed available while a reset was armed")
		. is_false()
	)
	assert_dict(screen.accept()).is_empty()


func test_format_loss_never_renders_a_signed_zero() -> void:
	assert_str(DecayScreen.format_loss(0.0)).is_equal("0")
	assert_str(DecayScreen.format_loss(3.0)).is_equal("3")
	assert_str(DecayScreen.format_loss(2.5)).is_equal("2.5")


## The bug the ticket names verbatim: an untouched row must never read "-0.0".
func test_an_untouched_row_never_shows_a_negative_zero_share() -> void:
	var screen := _screen()
	screen.open_with_debt(_debt_fixture("01_basic.json"))

	var row := screen.get_node("Panel/Rows/Row0") as HBoxContainer
	var share := row.get_node("Share") as Label
	assert_str(share.text).is_equal("0")


## Holding `More` steps once on press, then keeps stepping once the repeat
## deadline backdates into the past, and stops the instant the button is
## released -- released state must not keep firing off a stale deadline (R4).
func test_holding_more_repeats_the_step_past_the_initial_delay() -> void:
	var screen := _screen()
	screen.open_with_debt(_debt_fixture("01_basic.json"))
	var row := screen.get_node("Panel/Rows/Row0") as HBoxContainer
	var more := row.get_node("More") as Button

	more.button_down.emit()
	assert_float(screen.allocated_total()).is_equal_approx(1.0, 0.001)

	screen.repeat_next_ms = Time.get_ticks_msec() - 1
	await get_tree().process_frame
	assert_float(screen.allocated_total()).is_equal_approx(2.0, 0.001)

	more.button_up.emit()
	screen.repeat_next_ms = Time.get_ticks_msec() - 1
	await get_tree().process_frame
	(
		assert_float(screen.allocated_total())
		. override_failure_message("releasing the button did not stop the repeat")
		. is_equal_approx(2.0, 0.001)
	)


## The same hold, but with the physical shift key down the whole time -- every
## step it fires, including the first, must move by 5 rather than 1.
func test_holding_more_with_shift_steps_by_five() -> void:
	var screen := _screen()
	screen.open_with_debt(_debt_fixture("01_basic.json"))
	var row := screen.get_node("Panel/Rows/Row0") as HBoxContainer
	var more := row.get_node("More") as Button

	Input.parse_input_event(_key_event(KEY_SHIFT, true))
	Input.flush_buffered_events()
	more.button_down.emit()
	more.button_up.emit()
	Input.parse_input_event(_key_event(KEY_SHIFT, false))
	Input.flush_buffered_events()

	assert_float(screen.allocated_total()).is_equal_approx(5.0, 0.001)


## Up/down move the selection, left/right adjust the selected row's share, and
## enter accepts only when the sum rule is already satisfied -- pressing it
## early must neither close the screen nor emit anything (R6).
func test_keyboard_navigation_selects_and_adjusts_rows() -> void:
	var screen := _screen()
	screen.open_with_debt(_debt_fixture("01_basic.json"))
	var captured: Array = []
	screen.distribution_ready.connect(func(doc: Dictionary) -> void: captured.append(doc))

	Input.action_press("ui_down")
	await get_tree().process_frame
	Input.action_release("ui_down")
	assert_int(screen.selected_index()).is_equal(1)

	Input.action_press("ui_right")
	await get_tree().process_frame
	Input.action_release("ui_right")
	assert_float(screen.allocated_total()).is_equal_approx(1.0, 0.001)

	Input.action_press("ui_accept")
	await get_tree().process_frame
	Input.action_release("ui_accept")

	assert_array(captured).is_empty()
	(
		assert_bool(screen.visible)
		. override_failure_message("accept closed the screen on a sum that did not match the debt")
		. is_true()
	)


## The offline sandbox is the ordinary configuration, and it has to stay playable
## with no Python process anywhere near it: no debt, no screen, one warning.
func test_a_death_with_no_oracle_still_sends_the_player_home() -> void:
	_checkpoint().touch(_player)
	_player.global_position = Vector2(250.0, 0.0)

	_arena.game_over.handle_death(_player)
	await _finish_death()

	assert_int(_arena.decay_client.unconfigured_skips).is_equal(1)
	assert_vector(_player.global_position).is_equal_approx(
		_checkpoint().global_position, Vector2.ONE
	)
	assert_int(_player.decay_seq).is_equal(0)
	assert_float(_player.decay_pending).is_equal_approx(0.0, 0.001)
	assert_array(_player.decay_skills).is_empty()


func test_the_warp_menu_can_send_the_player_to_another_floors_checkpoint() -> void:
	_checkpoint().touch(_player)
	var home_key := FloorState.checkpoint_key(0, _checkpoint().room_id)
	_arena.floor_loader.load_floor(1)
	assert_int(_arena.floor_index).is_equal(1)

	var menu := _menu_for(_player)
	assert_bool(menu.select(home_key)).is_true()

	assert_int(_arena.floor_index).is_equal(0)
	assert_vector(_player.global_position).is_equal_approx(
		_checkpoint().global_position, Vector2.ONE
	)
	await _retire_floors()


## The request shape only, the same split `test_floor_loader.gd` states for the
## oracle path: an actor id carries a colon, which has to survive into the URL as
## an escape rather than a second path segment.
func test_the_decay_urls_escape_the_actor_id() -> void:
	assert_str(DecayClient.deaths_url("http://oracle/", "world-1", "player:1")).is_equal(
		"http://oracle/worlds/world-1/actors/player%3A1/deaths"
	)
	assert_str(DecayClient.decay_url("http://oracle", "world-1", "player:1")).is_equal(
		"http://oracle/worlds/world-1/actors/player%3A1/decay"
	)
	assert_array(OracleHttp.build_headers("")).is_empty()
	assert_array(OracleHttp.build_headers("shh")).contains(["X-Isekai-Token: shh"])


## A floor left behind is retired with `queue_free`, so a test that built more
## than one has to give the frame that actually runs them — otherwise the whole
## subtree survives the suite as orphans. The same trailing await
## `test_descent_and_warp.gd` makes after a descent.
func _retire_floors() -> void:
	await get_tree().process_frame


## `SceneTree.physics_frame` fires immediately *before* the step, so awaiting it
## once resumes ahead of `Arena._physics_process`. The second await carries the
## whole frame, deferred frees included.
func _finish_death() -> void:
	_arena.game_over.death_deadline_ms = Time.get_ticks_msec() - 1
	await get_tree().physics_frame
	await get_tree().process_frame


## Awaits `_SETTLE_PHYSICS_TICKS` physics/process frame pairs, giving the
## broadphase room to catch up with a scripted position change (see the
## constant's own doc comment above).
func _settle_physics() -> void:
	for _tick in _SETTLE_PHYSICS_TICKS:
		await get_tree().physics_frame
		await get_tree().process_frame


func _screen() -> DecayScreen:
	var screen: DecayScreen = auto_free(DecayScreen.new())
	add_child(screen)
	return screen


func _debt_fixture(file_name: String) -> Dictionary:
	return TestSupport.make_floor_doc(
		"%s/fixtures/decay_debt/valid/%s" % [ContractLoader.contract_dir(), file_name]
	)


func _corpses() -> Array:
	var found: Array = []
	var root := _arena.get_node_or_null("Floor")
	if root == null:
		return found
	for child in root.get_children():
		if child is Body:
			found.append(child)
	return found


func _a_hollow() -> EnemySquare:
	for child in _arena.actors.get_children():
		if child is EnemySquare and (child as EnemySquare).actor_id != FloorSpawner.BOSS_ACTOR_ID:
			return child as EnemySquare
	return null


func _hollow_ids() -> Array:
	var ids: Array = []
	for child in _arena.actors.get_children():
		if child is EnemySquare and (child as EnemySquare).actor_id != FloorSpawner.BOSS_ACTOR_ID:
			ids.append((child as EnemySquare).actor_id)
	return ids


## The same two fields `PlayerLocalSurfaces._attach_warp_menu` sets, built here
## so the suite drives `select()` without a local peer for `is_local_player()`
## to agree with — the same helper `test_descent_and_warp.gd` carries.
func _menu_for(player: PlayerActor) -> WarpMenu:
	var menu: WarpMenu = auto_free(WarpMenu.new())
	add_child(menu)
	menu.arena = _arena
	menu.player = player
	menu.refresh()
	return menu


func _checkpoint() -> Checkpoint:
	return _arena.find_child("Checkpoint", true, false) as Checkpoint


## A raw physical keydown/keyup fed straight to the `Input` singleton --
## `DecayScreen` reads `Input.is_key_pressed()` directly for shift, not an
## action, so a suite driving that has to speak the same physical-key language
## rather than press an action nothing binds to.
func _key_event(keycode: Key, is_pressed: bool) -> InputEventKey:
	var event := InputEventKey.new()
	event.keycode = keycode
	event.physical_keycode = keycode
	event.pressed = is_pressed
	return event
