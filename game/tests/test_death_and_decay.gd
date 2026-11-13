extends GdUnitTestSuite

# Death, the corpse it leaves, and the warp home (D-DEATH). What a death keeps is
# chosen on the downed panel (RFC 0007 B3; `test_let_go_and_rebirth.gd`), so
# nothing here opens after one.
#
# The oracle half is never stood up here, matching `test_floor_loader.gd`'s own
# split: the offline sandbox is the ordinary configuration, so the death flow is
# driven end to end with no oracle at all. No run is started, so every death
# takes the in-place respawn rather than ending a run.

## Godot's Area2D overlap detection (and the `body_entered`/`body_exited`
## signals it drives) lags a real position change by a few physics ticks under
## the headless runner, not one -- a single `physics_frame`/`process_frame`
## pair is what `TestSupport.finish_death()` needs for its own deadline-driven
## respawn, but a test that teleports a player onto or off a trigger's tile and
## then waits on the resulting signal needs several ticks of room for the
## broadphase to catch up (#96).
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
	await TestSupport.finish_death(self, _arena)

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
	await TestSupport.finish_death(self, _arena)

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
	await TestSupport.finish_death(self, _arena)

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
	await TestSupport.finish_death(self, _arena)

	(
		assert_float(_player.exhaustion_component.current)
		. override_failure_message("the death reset clears the pool that was killing you")
		. is_equal_approx(0.0, 0.01)
	)


func test_a_death_before_any_checkpoint_sends_the_player_to_the_entry_room() -> void:
	_player.global_position = Vector2(300.0, 200.0)

	_arena.game_over.handle_death(_player)
	await TestSupport.finish_death(self, _arena)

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
	await TestSupport.finish_death(self, _arena)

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
	# The second lands on the first landing candidate beside the first player
	# rather than on it: two bodies put down on one point cannot step apart
	# (`FloorSpawner.landing_position`).
	var first_candidate: Vector2 = FloorSpawner.ENTRY_SPAWN_OFFSETS[0]
	(
		assert_vector(other.global_position)
		. override_failure_message("the second player to warp was left at the entry room")
		. is_equal_approx(checkpoint.global_position + first_candidate, Vector2.ONE)
	)
	(
		assert_float(other.global_position.distance_to(_player.global_position))
		. override_failure_message("the two warps landed on each other")
		. is_greater_equal(Arena.TILE_PX)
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

	_arena.game_over.handle_death(_player)
	await TestSupport.finish_death(self, _arena)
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
	await TestSupport.finish_death(self, _arena)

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
	await TestSupport.finish_death(self, _arena)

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
	await TestSupport.finish_death(self, _arena)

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
	await TestSupport.finish_death(self, _arena)
	# `TestSupport.finish_death()`'s own comment: `physics_frame` fires *before*
	# the step, so a lone await resumes ahead of `Arena._physics_process` --
	# pairing it with `process_frame` is what actually carries one further
	# completed physics step past the respawn tick `TestSupport.finish_death()`
	# already landed.
	await TestSupport.advance_one_physics_frame(self)
	var corpse := _arena.corpse_ledger.recoverable_body(_player.actor_id)
	assert_bool(corpse != null).is_true()
	if corpse == null:
		return

	assert_bool(corpse.touch(_player)).is_true()

	assert_int(_player.carried_currency).is_equal(17)
	assert_bool(_arena.corpse_ledger.recoverable_body(_player.actor_id) == null).is_true()


## A death, the warp home and a corpse recovery, chained together rather than
## exercised in three unrelated tests the way the rest of this suite splits them.
func test_a_death_a_respawn_and_a_corpse_recovery_chain_together() -> void:
	_checkpoint().touch(_player)
	_player.carried_currency = 40
	_player.global_position = Vector2(150.0, -20.0)

	_arena.game_over.handle_death(_player)
	await TestSupport.finish_death(self, _arena)

	var corpse := _arena.corpse_ledger.recoverable_body(_player.actor_id)
	assert_bool(corpse != null).override_failure_message("no body was dropped").is_true()
	if corpse == null:
		return
	assert_int(corpse.currency).is_equal(40)
	assert_bool(_player.is_dead).is_false()

	assert_bool(_arena.corpse_ledger.recover_body(_player, corpse)).is_true()
	assert_int(_player.carried_currency).is_equal(40)
	(
		assert_bool(_arena.corpse_ledger.recoverable_body(_player.actor_id) == null)
		. override_failure_message("the corpse survived its own recovery")
		. is_true()
	)


## RFC 0007 B3: the downed panel is where the price of a death is chosen, so no
## decay screen or rebirth fork opens after one — the body is simply sent home
## once the beat ends, with no Python process anywhere near it.
func test_a_death_opens_no_decay_screen_or_rebirth_fork() -> void:
	_checkpoint().touch(_player)
	_player.global_position = Vector2(250.0, 0.0)

	_arena.game_over.handle_death(_player)
	await TestSupport.finish_death(self, _arena)

	assert_vector(_player.global_position).is_equal_approx(
		_checkpoint().global_position, Vector2.ONE
	)
	for layer: String in ["DecayLayer", "RebirthLayer"]:
		(
			assert_object(_player.get_node_or_null(layer))
			. override_failure_message("a death still attaches %s" % layer)
			. is_null()
		)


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


## A floor left behind is retired with `queue_free`, so a test that built more
## than one has to give the frame that actually runs them — otherwise the whole
## subtree survives the suite as orphans. The same trailing await
## `test_descent_and_warp.gd` makes after a descent.
func _retire_floors() -> void:
	await get_tree().process_frame


## Awaits `_SETTLE_PHYSICS_TICKS` physics/process frame pairs, giving the
## broadphase room to catch up with a scripted position change (see the
## constant's own doc comment above).
func _settle_physics() -> void:
	for _tick in _SETTLE_PHYSICS_TICKS:
		await TestSupport.advance_one_physics_frame(self)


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
