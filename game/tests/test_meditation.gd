extends GdUnitTestSuite

# Meditation (D-MEDITATE), which replaces #143's checkpoint rest. Every touch on
# a checkpoint attempts one, including the first; what decides whether it lands
# is neutral ground (the hub, or a floor whose clear flag is set) and being out
# of combat. What it gives back is hp, mana, exhaustion and the ceiling the
# downed panel spent (RFC 0007 B1) -- and, unlike the rest it replaces, nothing
# at all to the floor's roster. Standing that back up is the leave-timer's job
# now (D-ASCENT, `test_floor_respawn.gd`).
#
# Driven through `Checkpoint.touch()` rather than real physics frames, the same
# split `test_descent_and_warp.gd` uses.

const HOSTILE_ID := TestSupport.ROOM_ONE_HOSTILE_ID
const HURT_HP := 40.0
const HURT_MANA := 5.0
const HURT_WILL := 10.0
const HURT_EXHAUSTION := 35.0

var _arena: Arena
var _player: PlayerActor
var _checkpoint: Checkpoint
var _meditations: Array = []


func before_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()
	_meditations = []
	# A plain method rather than a lambda, so `after_test` disconnects exactly
	# what this connected: `EventSink` is an autoload and outlives the suite.
	EventSink.meditate_submitted.connect(_record_meditate)
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player("player:meditating"))
	_arena.actors.add_child(_player, true)
	_build(0)


func after_test() -> void:
	EventSink.meditate_submitted.disconnect(_record_meditate)
	EventSink.clear()
	DamageNumbers.clear()
	await get_tree().process_frame
	TestSupport.assert_input_flag_clear(self)


## The #143 rule was that a recording touch is never a rest. Meditation drops it:
## the gate is where you are standing and whether anything is swinging at you,
## not how many times you have been here.
func test_touching_an_unrecorded_checkpoint_still_meditates_on_neutral_ground() -> void:
	_hurt(_player)

	assert_bool(_checkpoint.touch(_player)).is_true()

	assert_float(_player.hp).is_equal(_player.hp_max)
	assert_float(_player.mana_component.current).is_equal(
		_player.mana_component.mana_params.max_mana
	)
	assert_int(_meditations.size()).is_equal(1)


func test_meditation_succeeds_in_the_hub_before_it_is_cleared() -> void:
	assert_bool(_arena.is_floor_cleared()).is_false()
	_hurt(_player)

	assert_bool(_arena.meditation.try_meditate(_player)).is_true()

	assert_float(_player.hp).is_equal(_player.hp_max)


func test_meditation_succeeds_on_a_cleared_floor() -> void:
	_build(1)
	_clear_the_floor()
	_hurt(_player)

	assert_bool(_arena.meditation.try_meditate(_player)).is_true()

	assert_float(_player.hp).is_equal(_player.hp_max)


## Only floor zero has a hub. Below it, a refill has to be earned by ending the
## floor first.
func test_meditation_is_refused_on_an_uncleared_non_hub_floor() -> void:
	_build(1)
	_hurt(_player)

	assert_bool(_arena.meditation.try_meditate(_player)).is_false()

	assert_float(_player.hp).is_equal(HURT_HP)
	assert_array(_meditations).is_empty()


## The same "in combat" predicate mana is spent under (D-MANA/D-RED), reused
## rather than reinvented: a refill in the middle of a swing would be the one
## way out of the pressure the whole curve exists to apply.
func test_meditation_is_refused_in_combat() -> void:
	var enemy: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(
			_arena, "enemy:adjacent", _player.global_position + Vector2(16.0, 0.0)
		)
	)
	assert_bool(_player.verb_controller.is_in_combat()).is_true()
	_hurt(_player)

	assert_bool(_arena.meditation.try_meditate(_player)).is_false()

	assert_float(_player.hp).is_equal(HURT_HP)
	assert_object(enemy).is_not_null()


## `Checkpoint.touch` still records on every touch, so a refused meditation must
## not read as a heal that quietly happened anyway.
func test_a_checkpoint_touch_that_cannot_meditate_does_not_heal() -> void:
	_build(1)
	_hurt(_player)

	_checkpoint.touch(_player)

	assert_float(_player.hp).is_equal(HURT_HP)
	assert_float(_player.mana_component.current).is_equal(HURT_MANA)
	assert_array(_meditations).is_empty()


## D-EXHAUST names two things that clear the red's residue: death, and this.
## `GameOverFlow._respawn_player_after_death` has always done the other half.
## `HURT_EXHAUSTION` (35.0) sits below `Meditation.BASE_DEPTH` (40.0) with the
## player's default `calm_bonus` of 0.0, so this exercises a full clear —
## the partial-clear and maximum-calm cases live in the tests below.
func test_meditation_clears_exhaustion() -> void:
	_hurt(_player)
	assert_float(_player.exhaustion_component.current).is_equal(HURT_EXHAUSTION)

	assert_bool(_arena.meditation.try_meditate(_player)).is_true()

	assert_float(_player.exhaustion_component.current).is_equal(0.0)


## Acceptance #1: at the base depth (no calm bonus), exhaustion above the depth
## leaves residue rather than clearing fully.
func test_meditation_at_base_depth_leaves_residue_when_exhaustion_exceeds_it() -> void:
	var exhaustion_before := Meditation.BASE_DEPTH + 30.0
	_player.exhaustion_component.current = exhaustion_before

	assert_bool(_arena.meditation.try_meditate(_player)).is_true()

	assert_float(_player.exhaustion_component.current).is_equal(30.0)
	assert_float(_player.hp).is_equal(_player.hp_max)
	assert_float(_player.mana_component.current).is_equal(
		_player.mana_component.mana_params.max_mana
	)


## Acceptance #2: reproducing today's behaviour at the top of the calm curve.
## `CALM_BONUS_CAP` (100.0) is cited from `oracle/isekai_oracle/domain/vitals.py`,
## sized so a fully-grown body's base depth plus bonus always reaches a full
## clear regardless of what the game's own base depth is.
func test_meditation_at_maximum_calm_clears_fully() -> void:
	_player.calm_bonus = 100.0
	_player.exhaustion_component.current = 100.0

	assert_bool(_arena.meditation.try_meditate(_player)).is_true()

	assert_float(_player.exhaustion_component.current).is_equal(0.0)


## The B5 split, stated directly: #143 paired the refill with a roster rebuild,
## and D-ASCENT moves the rebuild onto the leave timer. A hostile put down before
## a meditation is still down after it.
func test_meditation_does_not_stand_the_floors_roster_back_up() -> void:
	var hostile := _arena.actor_for_id(HOSTILE_ID)
	assert_object(hostile).is_not_null()
	hostile.take_damage(hostile.hp_max * 2.0, "player:meditating")
	TestSupport.fall_through_downed(_arena)
	assert_bool(_arena.floor_state.is_spawn_dead(_arena.floor_index, HOSTILE_ID)).is_true()

	assert_bool(_arena.meditation.try_meditate(_player)).is_true()

	(
		assert_bool(_arena.floor_state.is_spawn_dead(_arena.floor_index, HOSTILE_ID))
		. override_failure_message("a meditation cleared the floor's dead-spawn record")
		. is_true()
	)


## Acceptance #3, first half: residue is carried on the body, not reset by a
## floor rebuild. `_build` only replaces the floor root (`Arena.build_floor` /
## `_retire_current_floor` never touch the player node), so a rebuild is the
## right probe for "does something un-owned by meditation clear this".
func test_residue_survives_a_floor_transition() -> void:
	var exhaustion_before := Meditation.BASE_DEPTH + 30.0
	_player.exhaustion_component.current = exhaustion_before
	assert_bool(_arena.meditation.try_meditate(_player)).is_true()
	var residue_after_meditation := _player.exhaustion_component.current

	_build(1)

	assert_float(_player.exhaustion_component.current).is_equal(residue_after_meditation)


## Acceptance #3, second half: a later meditation on the next floor reports the
## carried-over residue as its starting point, not a reset baseline.
func test_a_later_meditation_after_a_floor_transition_reports_the_carried_residue() -> void:
	var exhaustion_before := Meditation.BASE_DEPTH + 30.0
	_player.exhaustion_component.current = exhaustion_before
	assert_bool(_arena.meditation.try_meditate(_player)).is_true()
	var residue_after_first_meditation := _player.exhaustion_component.current

	_build(1)
	_clear_the_floor()
	_meditations.clear()

	assert_bool(_arena.meditation.try_meditate(_player)).is_true()

	var payload: Dictionary = _meditations[0]
	assert_float(float(payload["exhaustion_cleared"])).is_equal(residue_after_first_meditation)
	assert_float(float(payload["exhaustion_residue"])).is_equal(0.0)


## Will is the social pool and a meditation is not a conversation. Healing it
## here would hand back a break the floor's NPCs actually earned.
func test_meditating_leaves_will_unchanged() -> void:
	_hurt(_player)

	_checkpoint.touch(_player)

	assert_float(_player.will).is_equal(HURT_WILL)


## `Meditation.try_meditate` runs on the authority, where every connected body is
## in reach -- so the meditating player has to be named rather than swept for,
## exactly as `warp_to` names its mover.
func test_meditating_heals_only_the_meditating_player() -> void:
	var other: PlayerActor = auto_free(TestSupport.make_player("player:other"))
	_arena.actors.add_child(other, true)
	other.global_position = _player.global_position
	_hurt(_player)
	_hurt(other)

	_checkpoint.touch(_player)

	(
		assert_float(other.hp)
		. override_failure_message("a second player was healed by someone else's meditation")
		. is_equal(HURT_HP)
	)
	assert_float(other.mana_component.current).is_equal(HURT_MANA)
	assert_float(other.exhaustion_component.current).is_equal(HURT_EXHAUSTION)


func test_meditating_emits_a_meditate_link_payload() -> void:
	_checkpoint.touch(_player)

	assert_int(_meditations.size()).is_equal(1)
	var payload: Dictionary = _meditations[0]
	assert_str(str(payload["actor"])).is_equal("player:meditating")
	assert_int(int(payload["floor"])).is_equal(_arena.floor_index)
	assert_int(int(payload["t_ms"])).is_greater_equal(0)
	assert_array(ContractLoader.validate("meditate", payload)).is_empty()
	var frame := {"type": "meditate", "seq": 1, "payload": payload}
	assert_array(ContractLoader.validate("link_message", frame)).is_empty()


## RFC 0006 A3: the frame says how much exhaustion the meditation cleared and
## how much remained, so a later reader can tell a full clear from a partial
## one. `HURT_EXHAUSTION` is below `Meditation.BASE_DEPTH`, so this is the
## full-clear case; the case with residue is below.
func test_meditating_reports_how_much_exhaustion_was_cleared_and_what_remained() -> void:
	_hurt(_player)

	assert_bool(_arena.meditation.try_meditate(_player)).is_true()

	var payload: Dictionary = _meditations[0]
	assert_float(float(payload["exhaustion_cleared"])).is_equal(HURT_EXHAUSTION)
	assert_float(float(payload["exhaustion_residue"])).is_equal(0.0)


func test_meditating_reports_the_cleared_and_residual_split_when_exhaustion_exceeds_depth() -> void:
	var exhaustion_before := Meditation.BASE_DEPTH + 30.0
	_player.exhaustion_component.current = exhaustion_before

	assert_bool(_arena.meditation.try_meditate(_player)).is_true()

	var payload: Dictionary = _meditations[0]
	assert_float(float(payload["exhaustion_cleared"])).is_equal(Meditation.BASE_DEPTH)
	assert_float(float(payload["exhaustion_residue"])).is_equal(30.0)


func test_a_meditate_frame_missing_its_actor_is_refused() -> void:
	var frame := {"type": "meditate", "seq": 4, "payload": {"floor": 0, "t_ms": 10}}

	assert_array(ContractLoader.validate("link_message", frame)).is_not_empty()


## A meditation is a beat, not a screen: the only thing it puts in front of the
## player is the same floating text every other reported moment uses.
func test_meditating_stamps_a_meditated_beat_and_plays_no_menu() -> void:
	var controls_before := _control_count()
	var stamped_before := _player.last_rest_at_ms

	_checkpoint.touch(_player)
	await _settle()

	assert_int(_player.last_rest_at_ms).is_not_equal(stamped_before)
	(
		assert_array(_floating_texts())
		. override_failure_message("a meditation left no floating text behind")
		. contains(["Rested."])
	)
	(
		assert_int(_control_count())
		. override_failure_message("a meditation opened a screen instead of playing a beat")
		. is_equal(controls_before)
	)


## RFC 0007 B1, AC1: the downed panel spends off `hp_max` (D-DOWNED), and a
## meditation is what gives that spend back (D-MEDITATE).
func test_meditation_restores_ceiling_spent_on_the_downed_panel() -> void:
	var ceiling := 100.0
	var struggle_cost := _player.downed_panel_params.struggle_cost
	_spend_a_struggle(ceiling)
	assert_float(_player.hp_max).is_equal(ceiling - struggle_cost)

	assert_bool(_arena.meditation.try_meditate(_player)).is_true()

	assert_float(_player.hp_max).is_equal(ceiling)
	assert_float(_player.hp).is_equal(_player.hp_max)


## RFC 0007 B1, AC2: the scar's cut is `hp_max`'s other writer and is
## permanent for the run, so a meditation restores the panel's spend and only
## that.
func test_meditation_does_not_restore_a_scars_cut_to_the_ceiling() -> void:
	var ceiling := 100.0
	var struggle_cost := _player.downed_panel_params.struggle_cost
	_spend_a_struggle(ceiling)
	_arena.run_state.scars = 1
	_arena.run_state.apply_to_player(_player)
	assert_float(_player.hp_max).is_equal(ceiling - struggle_cost - 8.0)

	assert_bool(_arena.meditation.try_meditate(_player)).is_true()

	(
		assert_float(_player.hp_max)
		. override_failure_message("meditation refunded a scar's cut to the ceiling")
		. is_equal(ceiling - 8.0)
	)


## RFC 0007 B1, AC3: the spend is carried on the body, so a floor rebuild does
## not quietly hand it back; only the next meditation does.
func test_ceiling_spent_on_the_panel_survives_a_floor_transition_until_meditation() -> void:
	var ceiling := 100.0
	_spend_a_struggle(ceiling)
	var ceiling_after_spend := _player.hp_max

	_build(1)

	assert_float(_player.hp_max).is_equal(ceiling_after_spend)
	_clear_the_floor()
	assert_bool(_arena.meditation.try_meditate(_player)).is_true()
	assert_float(_player.hp_max).is_equal(ceiling)


## D-DEATH: nothing but the kept skill survives a death, so a ceiling the panel
## spent does not outlive one either. No active run, so the death takes the
## plain respawn path.
func test_death_and_respawn_restores_ceiling_spent_on_the_downed_panel() -> void:
	var ceiling := 100.0
	var struggle_cost := _player.downed_panel_params.struggle_cost
	_spend_a_struggle(ceiling)
	assert_float(_player.hp_max).is_equal(ceiling - struggle_cost)

	_arena.game_over.handle_death(_player)
	await TestSupport.finish_death(self, _arena)

	assert_bool(_player.is_dead).is_false()
	assert_float(_player.hp_max).is_equal(ceiling)
	assert_float(_player.hp).is_equal(_player.hp_max)


## The active-run half (RFC 0007 B3): with another body still standing, a death
## is reborn in place, and the in-place rebirth syncs the run's state to every
## body — `RunState.apply_to_player`, whose scar clamp floors `hp_max` at 20. It
## has to see the restored ceiling rather than the spent one: a spend of 90 off
## 100 leaves 10, which a clamp would floor to 20 and the restore would then lift
## to 110. Restored first, the ceiling comes back to exactly 100, and the death
## itself cuts no scar.
func test_an_in_place_rebirth_restores_ceiling_before_the_run_state_sync() -> void:
	_arena.run_state.active = true
	var standing: PlayerActor = auto_free(TestSupport.make_player("player:standing"))
	_arena.actors.add_child(standing, true)
	_player.downed_panel_params.struggle_cost = 90.0
	var ceiling := 100.0
	var struggle_cost := _player.downed_panel_params.struggle_cost
	_spend_a_struggle(ceiling)
	assert_float(_player.hp_max).is_equal(ceiling - struggle_cost)

	_arena.game_over.handle_death(_player)
	await TestSupport.finish_death(self, _arena)

	assert_bool(_player.is_dead).is_false()
	assert_bool(_player.is_game_over).is_false()
	assert_int(_arena.run_state.scars).is_equal(0)
	(
		assert_float(_player.hp_max)
		. override_failure_message("the in-place rebirth did not hand the spent ceiling back whole")
		. is_equal(ceiling)
	)


func _record_meditate(payload: Dictionary) -> void:
	_meditations.append(payload)


## Rebuilds the arena onto `floor`, leaving the player standing in its entry
## room -- which is where the checkpoint of every document below stands too, so
## the hub half of `Arena.is_neutral_ground` is reachable through the one
## trigger meditation actually has.
func _build(floor: int) -> void:
	_arena.build_floor(_floor_doc(floor))
	_checkpoint = TestSupport.find_checkpoint(_arena)
	assert_object(_checkpoint).is_not_null()


## Downs the player at `ceiling` and resolves one struggle that is sure to land,
## so the panel spends `struggle_cost` off `hp_max` and the body stands back up
## (D-DOWNED) — the same entry `test_downed_panel.gd` drives.
func _spend_a_struggle(ceiling: float) -> void:
	_player.downed_panel_params.struggle_chance = 1.0
	TestSupport.down_player(self, _player, ceiling)
	_arena.turn_controller.request_downed_action(_player.actor_id, DownedResolver.STRUGGLE)
	assert_bool(_player.is_downed).is_false()


func _clear_the_floor() -> void:
	for child in _arena.actors.get_children():
		if child is EnemySquare:
			(child as EnemySquare).hp = 0.0
	assert_bool(_arena.evaluate_floor_clear()).is_true()


func _hurt(player: PlayerActor) -> void:
	player.hp = HURT_HP
	player.will = HURT_WILL
	player.mana_component.current = HURT_MANA
	player.exhaustion_component.current = HURT_EXHAUSTION


func _settle() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().process_frame


func _floating_texts() -> Array:
	var texts: Array = []
	for label in DamageNumbers.live_labels():
		texts.append(label.text)
	return texts


## Every `Control` hanging off the player or the arena. A menu would be one more
## of them; the bars already there are the baseline each case compares against.
func _control_count() -> int:
	return _controls_under(_player) + _controls_under(_arena)


func _controls_under(node: Node) -> int:
	var found := 0
	for child in node.get_children():
		if child is Control:
			found += 1
		found += _controls_under(child)
	return found


## The checkpoint stands in the entry room on purpose: on floor zero that is the
## hub (D-HUB), which is the only place a meditation lands before a floor has
## been cleared. The hostile stands a room away so it cannot put the player in
## combat by proximity alone.
func _floor_doc(floor: int) -> Dictionary:
	return {
		"id": "floor:test:%d" % floor,
		"world": "test",
		"floor": floor,
		"seed": 1,
		"rooms":
		[
			{"id": "room:0", "kind": "entry", "depth": 0, "w": 12, "h": 8},
			{"id": "room:1", "kind": "chamber", "depth": 1, "w": 12, "h": 8},
		],
		"edges": [["room:0", "room:1"]],
		"spawns": [TestSupport.make_hostile_spawn("room:1", 0, 1)],
		"personas": [],
		"rumors": [],
		"checkpoint": "room:0",
		"heal_on_kill": 1.0,
		"stairs_room": "room:1",
		"respawn_after_ticks": 300_000,
	}
