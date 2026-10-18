extends GdUnitTestSuite

# The death beat (#83): what a dead body stops being, and what the killing blow
# leaves on screen for the length of the delay.
#
# Kept apart from `test_death_and_decay.gd`, which owns the corpse ledger and
# the decay debt: this suite is about the one authority rule underneath the
# beat -- a dead body leaves the target set -- and every seat in a verb it must
# stop filling (target, path-named target, observer).

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_arena.floor_loader.load_floor(0)
	_enemy = auto_free(TestSupport.make_enemy())
	_arena.actors.add_child(_enemy, true)
	TestSupport.place_at_edge_gap(_enemy, _player, 20.0)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


## A death that leaves the corpse a legal target is a death the fight never
## noticed: the delay is a beat, not a window in which the body keeps being
## swung at. `is_targetable()` is the one authority rule the whole beat rests
## on, so it is pinned directly before the behaviours below are pinned through
## it.
func test_a_dead_player_is_not_targetable() -> void:
	(
		assert_bool(_player.is_targetable())
		. override_failure_message("a living player has to be targetable")
		. is_true()
	)

	_arena.game_over.handle_death(_player)

	(
		assert_bool(_player.is_targetable())
		. override_failure_message("a dead player stayed in the target set")
		. is_false()
	)


## The search every attacker runs to pick something to swing at. A corpse that
## still answers it is a corpse the whole room keeps crowding around.
func test_a_dead_players_target_search_excludes_it() -> void:
	var reach: float = _enemy.verb_controller.verb_params.strike.range
	(
		assert_bool(_enemy.nearest_peer_in_range(reach) == _player)
		. override_failure_message("the fixture never had the player in range to begin with")
		. is_true()
	)

	_arena.game_over.handle_death(_player)

	(
		assert_bool(_enemy.nearest_peer_in_range(reach) == _player)
		. override_failure_message("a dead player was still returned by the target search")
		. is_false()
	)


## `EnemySquare._resolve_attack()` swings at `attack_target`, a reference it
## cached before the killing blow -- so the target search dropping the corpse
## is not enough on its own. The verb itself has to refuse the stale reference.
func test_no_verb_resolves_against_a_dead_player_with_a_stale_target() -> void:
	_arena.game_over.handle_death(_player)
	var hp_before := _player.hp

	var outcome := _enemy_resolves("strike", {"target": _player, "shape": Attack.SHAPE_SWING})

	assert_str(outcome).override_failure_message("a strike landed on a corpse").is_not_equal(
		"success"
	)
	assert_float(_player.hp).override_failure_message("the corpse took damage").is_equal_approx(
		hp_before, 0.001
	)


## The other half of the same rule, through the other aim shape: a remote peer
## names its target by path, so a corpse refused by reference but still
## reachable by path would go on collecting attention lines.
func test_observe_fails_against_a_dead_player_by_path() -> void:
	_arena.game_over.handle_death(_player)

	var outcome := _enemy_resolves("observe", {"target_path": _player.get_path()})

	(
		assert_str(outcome)
		. override_failure_message("an observe resolved against a corpse")
		. is_not_equal("success")
	)
	(
		assert_bool(_player.is_observed_by(_enemy.actor_id))
		. override_failure_message("an attention line landed on a corpse")
		. is_false()
	)


## The third seat a body can hold in a verb: not the actor, not the target, but
## a witness. A corpse witnessing the fight it just left would go on feeding the
## oracle observations from a body that is not there.
func test_a_dead_player_is_not_an_observer_of_a_nearby_event() -> void:
	_arena.game_over.handle_death(_player)

	var observers := _enemy_observers("dodge", {})

	(
		assert_array(observers)
		. override_failure_message("a corpse was recorded as an observer")
		. not_contains([_player.actor_id])
	)


## The bar has to read empty from the emptying blow on, which means that blow
## itself -- not the respawn -- is what empties it. Driven through the real
## damage chain rather than `handle_death()` directly, because that chain is
## what a player actually falls to. D-DOWNED: the blow downs the body; it does
## not kill it.
func test_hp_bar_reads_empty_immediately_after_the_killing_blow() -> void:
	_player.hp = 5.0

	_player.take_damage(999.0, "enemy:test")

	(
		assert_float(_player.hp_percent())
		. override_failure_message("the HP bar still had fill left on a downed player")
		. is_equal_approx(0.0, 0.001)
	)
	assert_bool(_player.is_downed).is_true()
	(
		assert_bool(_player.is_dead)
		. override_failure_message("the emptying blow killed the player instead of downing them")
		. is_false()
	)


## A downed body whose ceiling covers no panel option takes D-DOWNED's stated
## default: the ordinary death, down the same path a death always took.
func test_a_downed_players_fallthrough_is_the_ordinary_death() -> void:
	_player.hp_max = 1.0
	assert_bool(DownedResolver.can_afford_any(1.0, _player.downed_panel_params)).is_false()

	_player.take_damage(999.0, "enemy:test")

	assert_bool(_player.is_downed).is_false()
	assert_bool(_player.is_dead).is_true()
	assert_bool(_player.is_targetable()).is_false()


## The fallthrough asks every payer D-SACRIFICE offers (RFC 0007 B2): a ceiling
## too small for any option but still above the scar floor can pay with a scar,
## so the body stays downed rather than taking the ordinary death.
func test_a_downed_player_a_scar_can_still_pay_for_is_not_fallen_through() -> void:
	var params := _player.downed_panel_params
	params.struggle_cost = 50.0
	params.aggress_cost = 50.0
	params.escape_cost = 50.0
	params.call_out_cost = 50.0
	_player.hp_max = 40.0
	assert_bool(DownedResolver.can_afford_any(40.0, params)).is_false()
	assert_bool(_player.can_sacrifice_scar()).is_true()

	_player.take_damage(999.0, "enemy:test")

	assert_bool(_player.is_downed).is_true()
	assert_bool(_player.is_dead).is_false()


## `PlayerActor._watch_death_beat()` is the client-side half of the same beat:
## the overlay opening, holding, and lifting on the local peer alone. Read
## through `screens.death_overlay()` rather than built by hand -- `_ready()` already
## attaches the real one, since this fixture's `_player` reads as its own
## local player (no multiplayer peer in a bare test tree, so
## `is_local_player()` is vacuously true) the same way `test_local_camera.gd`'s
## unconnected fixtures do for the camera it attaches the same way.
## `_watch_death_beat()` is called directly rather than through
## `_physics_process()`, which this fixture never drives.
func test_death_beat_opens_and_holds_on_death() -> void:
	var overlay := _player.screens.death_overlay()

	_player.is_dead = true
	_player._watch_death_beat()

	(
		assert_bool(overlay.visible)
		. override_failure_message("the death beat did not open the overlay")
		. is_true()
	)
	(
		assert_bool(_player._death_beat_holding)
		. override_failure_message("the death beat did not start holding")
		. is_true()
	)


func test_death_beat_lifts_when_respawn_finishes_at_the_same_position() -> void:
	var overlay := _player.screens.death_overlay()
	_player.is_dead = true
	_player._watch_death_beat()

	_player.is_dead = false
	_player._watch_death_beat()

	(
		assert_bool(_player._death_beat_holding)
		. override_failure_message("the beat kept holding after the authority completed respawn")
		. is_false()
	)
	assert_bool(overlay.visible).is_true()  # It fades after input has been released.


func test_a_death_beat_stays_held_after_position_drift_until_respawn_completes() -> void:
	_player.is_dead = true
	_player._watch_death_beat()

	_player.global_position += Vector2(PlayerActor.RESPAWN_CUT_EPSILON_PX + 1.0, 0.0)
	_player._watch_death_beat()

	assert_bool(_player._death_beat_holding).is_true()


## Sub-epsilon jitter while still dead must not lift the overlay or re-arm input.
func test_sub_epsilon_jitter_does_not_lift_the_overlay_while_still_dead() -> void:
	var overlay := _player.screens.death_overlay()
	_player.is_dead = true
	_player._watch_death_beat()

	_player.global_position += Vector2(PlayerActor.RESPAWN_CUT_EPSILON_PX * 0.5, 0.0)
	_player._watch_death_beat()

	(
		assert_bool(_player._death_beat_holding)
		. override_failure_message("sub-epsilon jitter lifted the death beat early")
		. is_true()
	)
	(
		assert_bool(overlay.visible)
		. override_failure_message("sub-epsilon jitter hid the overlay early")
		. is_true()
	)


func test_respawn_at_the_same_checkpoint_releases_the_death_overlay() -> void:
	var checkpoint := _arena.floor_state.floor_root.get_node("Checkpoint") as Checkpoint
	var game_over_screen := _player.screens.game_over_screen()
	var key := FloorState.checkpoint_key(_arena.floor_index, checkpoint.room_id)
	_arena.floor_state.visited_checkpoints[key] = true
	_arena.floor_state.last_checkpoint_key = key
	_player.global_position = checkpoint.global_position
	_player.is_dead = true
	_player.is_game_over = true
	_player.game_over_reason = "stale terminal state"
	_player._game_over_seen = true
	game_over_screen.open(_player, _player.game_over_reason, _arena.floor_index)
	_player._watch_death_beat()

	_arena.game_over._respawn_player_after_death(_player)
	_player._watch_death_beat()
	_player._watch_game_over()

	assert_bool(_player.is_dead).is_false()
	assert_bool(_player._death_beat_holding).is_false()
	assert_bool(_player.is_game_over).is_false()
	assert_bool(game_over_screen.is_open()).is_false()


## D-DEATH: nothing but the kept skill survives a death, so a timed modifier
## (RFC 0012 B6) is gone at the respawn and every maximum it moved is back.
func test_respawn_after_death_clears_timed_modifiers_and_their_resource_deltas() -> void:
	var timed := {"when": null, "duration": {"turns": 50}}
	var prepared: Array = []
	var deltas := [
		["attr.str", -3.0],
		["resource.hp.max", -10.0],
		["resource.will.max", 10.0],
		["resource.mana.max", -20.0],
	]
	for index: int in deltas.size():
		var effect := timed.duplicate()
		effect.merge({"target": deltas[index][0], "op": "add", "value": deltas[index][1]})
		prepared.append(StatModifiers.prepare("skill:doomed", index, effect, 1.0, {}, {}))
	var hp_max := _player.hp_max
	var will_max := _player.will_max
	var max_mana := _player.mana_component.mana_params.max_mana
	StatModifiers.apply(_player, prepared)
	assert_int(_player.stat_modifiers.size()).is_equal(4)
	_player.is_dead = true

	_arena.game_over._respawn_player_after_death(_player)

	assert_array(_player.stat_modifiers).is_empty()
	assert_float(ActorAttributes.effective(_player, "str")).is_equal(ActorAttributes.NEUTRAL)
	assert_float(_player.hp_max).is_equal(hp_max)
	assert_float(_player.will_max).is_equal(will_max)
	assert_float(_player.mana_component.mana_params.max_mana).is_equal(max_mana)
	assert_float(_player.hp).is_equal(hp_max)
	assert_float(_player.will).is_equal(will_max)
	assert_float(_player.mana_component.current).is_equal(max_mana)


## The Event's `outcome`, which is all these tests read off a resolution.
func _enemy_resolves(verb: String, aim: Dictionary) -> String:
	var event: Dictionary = _enemy.verb_controller.resolve(verb, aim)
	return String(event["outcome"])


func _enemy_observers(verb: String, aim: Dictionary) -> Array:
	var event: Dictionary = _enemy.verb_controller.resolve(verb, aim)
	return event["observers"]
