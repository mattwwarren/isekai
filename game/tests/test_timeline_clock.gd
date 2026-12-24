extends GdUnitTestSuite

## D-CLOCK and D-SPEED as RFC 0009 B1 builds them: one authority-owned integer
## clock, a `speed` and a `next_at` on every body, and the beat — the player's
## decision resolves first, then every hostile action due before that player's
## next decision lands in clock order. At uniform speed it must read exactly as
## the one-action-per-rotation turn it replaced.

const _SEED := 20260927
const _WALL_HALF_PX := 12.0
const _WALL_LENGTH_PX := 400.0

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()
	_arena = _make_fight_arena()
	_player = _add_player(_arena)


func after_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


## Captured against the pre-clock `TurnBasedCombat` before it changed: a scripted
## four-decision fight against two hostiles, every speed at 1.0. Verb and outcome
## only, since which of two equally-due hostiles lands first is the seeded
## tie-break's to decide, not tree order's; each beat's hostile events are checked
## separately to come from both hostiles once.
##
## The two hostiles carry distinct archetypes so D-GROUP can never fold them into
## one horde: this pins two individual actions, not a group of two.
##
## Beats three and four moved with D-WINDOW (RFC 0009 B2). The capture read the
## beat-two dodge's 260 ms wall-clock window as still open two decisions later,
## because the whole script runs inside one frame; no player who pauses to pick a
## verb ever saw that. The dodge now answers its own beat only, so beat three's
## strikes land, and beat four's fresh block parries both blows — what a block
## answering a telegraphed attack yields in turn-based play.
func test_uniform_speed_resolves_the_pre_clock_event_sequence() -> void:
	var left := _add_enemy(_arena, "enemy:left", Vector2(-40.0, 0.0))
	left.archetype = "husk"
	var right := _add_enemy(_arena, "enemy:right", Vector2(40.0, 0.0))
	right.archetype = "choirmaster"
	var turns := _arena.turn_controller
	turns.begin_battle(_player)
	assert_int(turns.pending_attack_count(_player)).is_equal(2)

	var beats: Array = []
	_player.verb_controller.resolve("observe", {"target": right})
	beats.append(_take_events())
	_player.verb_controller.resolve("dodge", {})
	beats.append(_take_events())
	_player.verb_controller.resolve("strike", {"target": right})
	beats.append(_take_events())
	_player.verb_controller.resolve("block", {})
	beats.append(_take_events())

	var expected := [
		[["observe", "success"], ["strike", "success"], ["strike", "success"]],
		[["dodge", "success"], ["strike", "fail"], ["strike", "fail"]],
		[["strike", "success"], ["strike", "success"], ["strike", "success"]],
		[
			["block", "success"],
			["parry", "success"],
			["strike", "fail"],
			["parry", "success"],
			["strike", "fail"],
		],
	]
	assert_int(beats.size()).is_equal(expected.size())
	for beat: int in beats.size():
		var events: Array = beats[beat]
		var shape: Array = []
		var hostiles: Array = []
		for event: Array in events:
			shape.append([event[1], event[2]])
		for event: Array in events.slice(1):
			if event[0] != _player.actor_id:
				hostiles.append(event[0])
		hostiles.sort()
		assert_array(shape).override_failure_message("beat %d: %s" % [beat + 1, events]).is_equal(
			expected[beat]
		)
		assert_str(str(events[0][0])).is_equal(_player.actor_id)
		assert_array(hostiles).is_equal(["enemy:left", "enemy:right"])
	assert_int(turns.turn_index).is_equal(5)


## Acceptance: a body at 2.0 acts twice per beat against a player at 1.0, each
## action its own telegraph and landing, both after the player's decision.
func test_a_hostile_at_speed_two_acts_twice_per_beat() -> void:
	var fast := _add_enemy(_arena, "enemy:fast", Vector2(40.0, 0.0))
	fast.speed = 2.0
	var turns := _arena.turn_controller
	turns.begin_battle(_player)
	assert_int(turns.pending_attack_count(_player)).is_equal(2)

	for beat: int in 3:
		_player.verb_controller.resolve("observe", {"target": fast})
		var events := _take_events()
		(
			assert_array(_verbs_by(events, fast.actor_id))
			. override_failure_message("beat %d: %s" % [beat + 1, events])
			. is_equal(["strike", "strike"])
		)
		assert_str(str(events[0][0])).is_equal(_player.actor_id)
		assert_int(turns.pending_attack_count(_player)).is_equal(2)


## Acceptance (RFC 0021 B1): two bodies whose spawns set speeds 1.5 and 1.0, both due
## at once, over the player's next two actions. The fast one is due at 0, 467 and 934
## and the even one at 0 and 700, so it is three strikes to two.
func test_a_spawned_speed_of_one_and_a_half_acts_three_times_to_two() -> void:
	var fight := _spawned_speed_fight()
	assert_array(fight["next_at"]).is_equal([0, 0])
	assert_array(fight["intervals"]).is_equal([467, 700])
	var beats: Array = fight["beats"]
	var fast: Array = beats.map(
		func(beat: Array) -> int: return _verbs_by(beat, "enemy:fast").size()
	)
	var even: Array = beats.map(
		func(beat: Array) -> int: return _verbs_by(beat, "enemy:even").size()
	)
	assert_array(fast).override_failure_message(str(beats)).is_equal([2, 1])
	assert_array(even).override_failure_message(str(beats)).is_equal([1, 1])
	for beat: Array in beats:
		for event: Array in beat.slice(1):
			assert_str(str(event[1])).is_equal("strike")

	assert_array(_spawned_speed_fight()["beats"]).is_equal(beats)


## Acceptance: a body at 0.5 acts every other beat — on the first decision, not
## the second, again on the third — and always after the player's decision.
func test_a_hostile_at_speed_one_half_acts_every_other_beat() -> void:
	var slow := _add_enemy(_arena, "enemy:slow", Vector2(40.0, 0.0))
	slow.speed = 0.5
	var turns := _arena.turn_controller
	turns.begin_battle(_player)

	var cadence: Array = []
	for _beat: int in 4:
		var telegraphed := turns.pending_attack_count(_player)
		_player.verb_controller.resolve("observe", {"target": slow})
		var events := _take_events()
		assert_str(str(events[0][0])).is_equal(_player.actor_id)
		assert_int(_verbs_by(events, slow.actor_id).size()).is_equal(telegraphed)
		cadence.append(telegraphed)
	assert_array(cadence).is_equal([1, 0, 1, 0])


## Acceptance: the same seed resolves equally-due hostiles in the same order on
## every run, and that order is the seed's — some other seed reverses it, so it
## is not tree order wearing a seed.
func test_ties_resolve_in_the_same_seeded_order_on_every_run() -> void:
	var first := _tie_order(_SEED)
	var again := _tie_order(_SEED)
	assert_array(first).has_size(2)
	assert_array(again).is_equal(first)

	var reversing := _seed_reversing(first)
	assert_int(reversing).is_not_equal(0)
	var reversed := first.duplicate()
	reversed.reverse()
	assert_array(_tie_order(reversing)).is_equal(reversed)


## Settled A1 (ALT-b): the clock is run-scoped. A second fight after the first
## ends opens with the same one-action beat, never winds `current_tick` back,
## and draws a hostile's tie key afresh even when its id is reused.
func test_a_second_fight_after_the_first_reads_the_same_and_keeps_the_clock() -> void:
	var turns := _arena.turn_controller
	var first := _add_enemy(_arena, "enemy:test", Vector2(40.0, 0.0))
	turns.begin_battle(_player)
	for _beat: int in 3:
		_player.verb_controller.resolve("observe", {"target": first})
	var first_fight_tick := turns.current_tick
	assert_int(first_fight_tick).is_greater(0)
	var first_key := turns._clock.tie_key(first, _arena.run_state)

	_arena.actors.remove_child(first)
	turns._physics_process(0.0)
	assert_bool(turns._battle_started).is_false()
	assert_int(turns.current_tick).is_equal(first_fight_tick)
	EventSink.clear()

	_arena.run_state.run_seed = _SEED + 1
	var second := _add_enemy(_arena, "enemy:test", Vector2(40.0, 0.0))
	turns.begin_battle(_player)
	assert_int(turns.pending_attack_count(_player)).is_equal(1)
	assert_int(_player.next_at).is_greater_equal(turns.current_tick)
	var fresh_key := _arena.run_state.rng_for("clock:enemy:test").randi()
	assert_int(fresh_key).is_not_equal(first_key)
	assert_int(turns._clock.tie_key(second, _arena.run_state)).is_equal(fresh_key)

	# Actor and verb only: the player's observe is still on its wall-clock
	# cooldown from the first fight, which is D-COOLDOWN's to change, not this.
	_player.verb_controller.resolve("observe", {"target": second})
	var sequence: Array = []
	for event: Array in _take_events():
		sequence.append([event[0], event[1]])
	assert_array(sequence).is_equal([[_player.actor_id, "observe"], ["enemy:test", "strike"]])
	assert_int(turns.current_tick).is_greater(first_fight_tick)
	assert_int(turns.pending_attack_count(_player)).is_equal(1)


## The queue on its own: who is due strictly before the tick, in ascending
## order, a fast body repeating and a slow one waiting its turn.
func test_the_plan_lists_every_action_due_before_the_tick_in_clock_order() -> void:
	var clock := TimelineClock.new()
	var normal := _loose_enemy("enemy:normal", 1.0, 0)
	var fast := _loose_enemy("enemy:fast", 2.0, 0)
	var slow := _loose_enemy("enemy:slow", 0.5, 1400)
	var hostiles: Array[EnemySquare] = [slow, normal, fast]

	var plan := clock.due_action_plan(hostiles, 0, 700, _arena.run_state)

	assert_int(plan.size()).is_equal(3)
	assert_bool(plan.has(slow)).is_false()
	assert_object(plan[2]).is_same(fast)
	assert_int(plan.count(fast)).is_equal(2)
	assert_int(plan.count(normal)).is_equal(1)
	assert_int(normal.next_at).is_equal(0)
	assert_int(fast.next_at).is_equal(0)

	var later := clock.due_action_plan(hostiles, 1400, 2100, _arena.run_state)
	assert_int(later.count(slow)).is_equal(1)
	assert_int(later.count(fast)).is_equal(2)
	assert_int(later.count(normal)).is_equal(1)


## A body whose due time fell behind the decision being answered — it was out
## of reach while the player walked up — acts once at that decision, not once
## for every beat it missed.
func test_a_body_behind_the_decision_acts_once_rather_than_banking_its_missed_beats() -> void:
	var clock := TimelineClock.new()
	var behind := _loose_enemy("enemy:behind", 1.0, 0)
	var hostiles: Array[EnemySquare] = [behind]

	assert_int(clock.due_action_plan(hostiles, 2100, 2800, _arena.run_state).size()).is_equal(1)
	assert_int(clock.advance(behind, 2100)).is_equal(2100)
	assert_int(behind.next_at).is_equal(2800)


## D-GROUP through the real queue: twelve bodies of one archetype and speed band
## due at one tick are one horde entry of twelve.
func test_due_action_grouped_collapses_twelve_same_key_bodies_into_one_entry() -> void:
	var clock := TimelineClock.new()
	var hostiles := _hostile_group("husk", 1.0, 12)

	var groups := clock.due_action_grouped(hostiles, 0, 700, _arena.run_state)

	assert_int(groups.size()).is_equal(1)
	assert_int(groups[0].count()).is_equal(12)
	assert_str(groups[0].archetype).is_equal("husk")


## The grouped view sits beside the plan, never in place of it: the plan still
## lists every body once, in tie-key order, and the group holds the same bodies
## in the same order.
func test_due_action_grouped_keeps_due_action_plan_unchanged() -> void:
	var clock := TimelineClock.new()
	var hostiles := _hostile_group("husk", 1.0, 12)
	var expected := hostiles.duplicate()
	expected.sort_custom(
		func(left: EnemySquare, right: EnemySquare) -> bool:
			var left_key := clock.tie_key(left, _arena.run_state)
			var right_key := clock.tie_key(right, _arena.run_state)
			if left_key != right_key:
				return left_key < right_key
			return left.actor_id < right.actor_id
	)

	var plan := clock.due_action_plan(hostiles, 0, 700, _arena.run_state)
	var groups := clock.due_action_grouped(hostiles, 0, 700, _arena.run_state)

	assert_array(plan).is_equal(expected)
	assert_array(groups[0].members).is_equal(plan)
	for hostile: EnemySquare in hostiles:
		assert_int(hostile.next_at).is_equal(0)


## A fast pair's two repeat slots in one beat stay two actions of two.
func test_due_action_grouped_keeps_two_repeat_slots_of_a_fast_pair_as_two_actions() -> void:
	var clock := TimelineClock.new()
	var hostiles := _hostile_group("husk", 2.0, 2)

	var groups := clock.due_action_grouped(hostiles, 0, 700, _arena.run_state)

	assert_int(groups.size()).is_equal(2)
	for group: HordeGroupAction in groups:
		assert_int(group.count()).is_equal(2)


func test_advance_reschedules_by_the_base_interval_over_speed() -> void:
	var clock := TimelineClock.new()
	var interval := TimelineClock.BASE_INTERVAL_TICKS
	for case: Array in [[1.0, interval], [2.0, interval / 2], [0.5, interval * 2]]:
		var body := _loose_enemy("enemy:%s" % case[0], case[0], 0)
		assert_int(clock.advance(body)).is_equal(0)
		assert_int(body.next_at).is_equal(case[1])
		assert_int(clock.advance(body)).is_equal(case[1])
		assert_int(body.next_at).is_equal(case[1] * 2)


## The tie key is drawn from the run seed and held for the fight; `reset()` is
## what lets the next fight draw it again.
func test_the_tie_key_is_seeded_cached_for_the_fight_and_redrawn_after_reset() -> void:
	var clock := TimelineClock.new()
	var body := _loose_enemy("enemy:keyed", 1.0, 0)
	var run_state := _arena.run_state
	var seeded := run_state.rng_for("clock:enemy:keyed").randi()
	assert_int(clock.tie_key(body, run_state)).is_equal(seeded)

	run_state.run_seed = _SEED + 1
	assert_int(clock.tie_key(body, run_state)).is_equal(seeded)
	clock.reset()
	assert_int(clock.tie_key(body, run_state)).is_equal(
		run_state.rng_for("clock:enemy:keyed").randi()
	)


## D-CLOCK out of a fight: a completed board step is the walker's decision, so
## it spends that body's interval on the one run clock — the clock does not
## stand still between fights.
func test_an_out_of_fight_step_advances_the_clock_by_the_walkers_interval() -> void:
	var turns := _arena.turn_controller
	var interval := TimelineClock.interval(_player)
	var mana := _player.mana_component
	mana.spend(mana.mana_params.max_mana)
	assert_bool(turns.is_combat_for(_player)).is_false()

	assert_bool(turns.request_player_move_step(_player, Vector2.RIGHT)).is_true()
	var after_first := turns.current_tick
	assert_int(_player.next_at).is_equal(after_first + interval)
	assert_float(mana.current).is_equal_approx(
		mana.mana_params.out_of_combat_regen_per_second * float(interval) / 1000.0, 0.001
	)
	assert_bool(turns.request_player_move_step(_player, Vector2.RIGHT)).is_true()

	(
		assert_int(turns.current_tick)
		. override_failure_message("a second out-of-fight step did not spend one interval")
		. is_equal(after_first + interval)
	)
	assert_int(_player.next_at).is_equal(turns.current_tick + interval)
	assert_int(_player.turns_taken).is_equal(2)


## A step a wall refuses moves nobody, so it is no decision and spends nothing.
func test_a_wall_blocked_out_of_fight_step_leaves_the_clock_where_it_was() -> void:
	var turns := _arena.turn_controller
	_add_wall(Vector2(_player.half_extent() + _WALL_HALF_PX, 0.0))
	var tick_before := turns.current_tick
	var next_before := _player.next_at

	for _press: int in 3:
		turns.request_player_move_step(_player, Vector2.RIGHT)

	assert_float(_player.global_position.x).is_less(1.0)
	assert_int(turns.current_tick).is_equal(tick_before)
	assert_int(_player.next_at).is_equal(next_before)
	assert_int(_player.turns_taken).is_equal(0)


## `turns_taken` is each body's own count of `advance` calls: the player's
## decision and each hostile landing are one apiece, whoever else acted.
func test_turns_taken_counts_each_bodys_own_advances() -> void:
	var enemy := _add_enemy(_arena, "enemy:counted", Vector2(40.0, 0.0))
	var turns := _arena.turn_controller
	turns.begin_battle(_player)

	for _beat: int in 3:
		_player.verb_controller.resolve("observe", {"target": enemy})

	assert_int(_player.turns_taken).is_equal(3)
	assert_int(enemy.turns_taken).is_equal(3)


## RFC 0009 B2's second acceptance (D-COOLDOWN): a cooldown counts the body's own
## turns, so a body at speed 2.0 gets its strike back in half the field ticks of
## one at 1.0. Each beat is one player interval (700 ticks); at two turns of
## cooldown the fast body lands once every beat and the slow one every other.
func test_a_body_at_speed_two_gets_its_strike_back_in_half_the_field_ticks() -> void:
	var fast := _add_enemy(_arena, "enemy:fast", Vector2(40.0, 0.0))
	fast.speed = 2.0
	var slow := _add_enemy(_arena, "enemy:slow", Vector2(-40.0, 0.0))
	for body: EnemySquare in [fast, slow]:
		body.verb_controller.verb_params.strike.cooldown_turns = 2
	var turns := _arena.turn_controller
	turns.begin_battle(_player)

	var landed := {fast.actor_id: [], slow.actor_id: []}
	for _beat: int in 4:
		_player.verb_controller.resolve("observe", {"target": slow})
		for event: Array in _take_events():
			if landed.has(event[0]) and event[1] == "strike":
				(landed[event[0]] as Array).append(event[2])

	(
		assert_array(landed[fast.actor_id])
		. override_failure_message("speed 2.0 at two turns: ready again every 700 ticks")
		. is_equal(["success", "fail", "success", "fail", "success", "fail", "success", "fail"])
	)
	(
		assert_array(landed[slow.actor_id])
		. override_failure_message("speed 1.0 at two turns: ready again every 1400 ticks")
		. is_equal(["success", "fail", "success", "fail"])
	)
	# Two own turns between landed strikes, in field ticks.
	assert_int(2 * TimelineClock.interval(fast)).is_equal(700)
	assert_int(2 * TimelineClock.interval(slow)).is_equal(1400)


## B3 (#948) on the clock: a shock rider pushes a hostile's `next_at`, and the
## queue reads it as due that much later.
func test_a_shocked_hostile_is_due_later_by_the_delay() -> void:
	var clock := TimelineClock.new()
	var hostile := _add_enemy(_arena, "enemy:shocked", Vector2(40.0, 0.0))
	hostile.next_at = 0
	var hostiles: Array[EnemySquare] = [hostile]
	assert_int(clock.due_action_plan(hostiles, 0, 350, _arena.run_state).size()).is_equal(1)

	BlowRider.attach(hostile, "shock", 1.0)

	assert_int(hostile.next_at).is_equal(350)
	assert_int(clock.due_action_plan(hostiles, 0, 350, _arena.run_state).size()).is_equal(0)
	assert_int(clock.due_action_plan(hostiles, 0, 351, _arena.run_state).size()).is_equal(1)
	assert_int(clock.advance(hostile)).is_equal(350)
	assert_int(hostile.next_at).is_equal(350 + TimelineClock.interval(hostile))


## R2: the push starts from the later of the hostile's `next_at` and now, so a
## stale hostile is delayed from the present, and nothing is ever moved earlier.
func test_the_delay_starts_from_now_for_a_stale_hostile_and_never_moves_a_body_earlier() -> void:
	var hostile := _add_enemy(_arena, "enemy:stale", Vector2(40.0, 0.0))
	_arena.turn_controller.current_tick = 2100
	hostile.next_at = 0

	BlowRider.attach(hostile, "shock", 1.0)

	assert_int(hostile.next_at).is_equal(2450)
	assert_int(hostile.next_at).is_greater(_arena.turn_controller.current_tick)

	# Beyond now + the cap already: the shock is a no-op, never a pull back.
	hostile.next_at = 5000
	BlowRider.attach(hostile, "shock", 1.0)

	assert_int(hostile.next_at).is_equal(5000)
	assert_int(hostile.next_at).is_greater_equal(5000)


## R6: a named bound on how far ahead of now a stack of delays can reach.
func test_stacked_delays_are_capped_at_now_plus_two_intervals() -> void:
	assert_int(BlowRider.SHOCK_MAX_PENDING_TICKS).is_equal(2 * TimelineClock.BASE_INTERVAL_TICKS)
	for now: int in [0, 2100]:
		_arena.turn_controller.current_tick = now
		var strong := _add_enemy(_arena, "enemy:strong:%d" % now, Vector2(40.0, 0.0))
		strong.next_at = now
		BlowRider.attach(strong, "shock", 4.0)
		BlowRider.attach(strong, "shock", 4.0)
		assert_int(strong.next_at).is_equal(now + 1400)

		var steady := _add_enemy(_arena, "enemy:steady:%d" % now, Vector2(40.0, 0.0))
		steady.next_at = now
		var seen: Array = []
		for _landing: int in 3:
			BlowRider.attach(steady, "shock", 2.0)
			seen.append(steady.next_at - now)
		assert_array(seen).is_equal([700, 1400, 1400])


## The accepted limit (R2): a hostile that never attacks is never committed, so
## its `next_at` goes stale below the beat floor and the floor clamps a small
## push away. A future fix that passes the floor in flips this test.
func test_a_delay_below_the_beat_floor_is_absorbed_the_accepted_limit() -> void:
	var clock := TimelineClock.new()
	var hostile := _add_enemy(_arena, "enemy:absorbed", Vector2(40.0, 0.0))
	hostile.next_at = 0
	var hostiles: Array[EnemySquare] = [hostile]
	var floor_tick := 1400

	BlowRider.attach(hostile, "shock", 1.0)

	assert_int(hostile.next_at).is_equal(350)
	var plan := clock.due_action_plan(hostiles, floor_tick, floor_tick + 700, _arena.run_state)
	assert_int(plan.size()).is_equal(1)
	assert_int(clock.advance(hostile, floor_tick)).is_equal(floor_tick)


## R5: the shock lands on the hostile after its attack was telegraphed, and that
## attack is not cancelled. It lands this beat at the delayed tick, and the
## delay shows in the hostile's following action. The skill trigger is primed
## out of the fight, so the priming dodges do not spend this fight's beats.
func test_a_shock_strike_delays_the_hostile_but_its_telegraphed_attack_still_lands_this_beat(
) -> void:
	SkillLedger.clear()
	(
		assert_bool(
			TestSupport.grant_to(_player, [EffectSupport.strike_effect("shock")], "skill:typed")
		)
		. is_true()
	)
	TestSupport.prime_dodge_burst(_player)
	# The priming dodges left the player ahead of the run clock; meet it there, so
	# the hostile joins on the player's schedule rather than behind its beat floor.
	TestSupport.set_tick(_arena, _player.next_at)
	var hostile := _add_enemy(_arena, "enemy:shocked-beat", Vector2(40.0, 0.0))
	hostile.hp_max = 1000.0
	hostile.hp = 1000.0
	var turns := _arena.turn_controller
	turns.begin_battle(_player)
	assert_int(turns.pending_attack_count(_player)).is_equal(1)
	var base := hostile.next_at
	var interval := TimelineClock.interval(hostile)
	_player.cooldowns.clear()
	_player.mana_component.reset()

	var strike := _player.verb_controller.resolve("strike", {"target": hostile})

	assert_str(str(strike["damage_type"])).is_equal("shock")
	assert_array(_verbs_by(_take_events(), hostile.actor_id)).is_equal(["strike"])
	assert_int(hostile.next_at).is_equal(base + 350 + interval)
	assert_int(turns.current_tick).is_greater_equal(base + 350)
	assert_int(turns.pending_attack_count(_player)).is_equal(1)

	_player.verb_controller.resolve("observe", {"target": hostile})

	assert_array(_verbs_by(_take_events(), hostile.actor_id)).is_equal(["strike"])
	assert_int(hostile.next_at).is_equal(base + 350 + 2 * interval)


## R1 solo: a shock on the player moves nothing on the clock or in the queue.
func test_a_shock_on_the_player_leaves_its_schedule_and_the_queue_alone_solo() -> void:
	var hostile := _add_enemy(_arena, "enemy:solo", Vector2(40.0, 0.0))
	var turns := _arena.turn_controller
	turns.begin_battle(_player)
	var player_next := _player.next_at
	var pending := turns.pending_attack_count(_player)
	var queue: Array = turns._turn_queue.duplicate()
	var hostile_next := hostile.next_at

	BlowRider.attach(_player, "shock", 4.0)

	assert_int(_player.next_at).is_equal(player_next)
	assert_int(turns.pending_attack_count(_player)).is_equal(pending)
	assert_array(turns._turn_queue).is_equal(queue)
	assert_int(hostile.next_at).is_equal(hostile_next)


func _add_wall(at: Vector2) -> StaticBody2D:
	var wall: StaticBody2D = auto_free(StaticBody2D.new())
	var shape := CollisionShape2D.new()
	var box := RectangleShape2D.new()
	box.size = Vector2(_WALL_HALF_PX * 2.0, _WALL_LENGTH_PX)
	shape.shape = box
	wall.add_child(shape)
	_arena.add_child(wall)
	wall.global_position = at
	return wall


func _tie_order(run_seed: int) -> Array:
	EventSink.clear()
	var arena := _make_fight_arena()
	arena.run_state.run_seed = run_seed
	var player := _add_player(arena)
	_add_enemy(arena, "enemy:a", Vector2(40.0, 0.0))
	_add_enemy(arena, "enemy:b", Vector2(-40.0, 0.0))
	arena.turn_controller.begin_battle(player)
	player.verb_controller.resolve("dodge", {})
	var order: Array = []
	for event: Array in _take_events():
		if event[1] == "strike":
			order.append(event[0])
	arena.turn_controller.enabled = false
	return order


## The first seed whose tie keys put `order`'s hostiles the other way round.
func _seed_reversing(order: Array) -> int:
	var run_state := _arena.run_state
	for candidate: int in range(1, 1000):
		run_state.run_seed = candidate
		var head := run_state.rng_for("clock:%s" % order[0]).randi()
		var tail := run_state.rng_for("clock:%s" % order[1]).randi()
		if tail < head:
			return candidate
	return 0


func test_interval_never_drops_below_one_tick() -> void:
	for speed: float in [1399.0, 1400.0, 1401.0, 1e6, 1e300]:
		var interval := TimelineClock.interval(_loose_enemy("floor:%s" % speed, speed, 0))
		assert_int(interval).is_greater_equal(1)
		if speed >= 1401.0:
			assert_int(interval).is_equal(1)


func test_a_tiny_positive_speed_keeps_a_positive_bounded_interval() -> void:
	for speed: float in [1e-30, 1e-300]:
		var interval := TimelineClock.interval(_loose_enemy("slow:%s" % speed, speed, 0))
		assert_int(interval).is_greater_equal(1)
		assert_int(interval).is_less_equal(TimelineClock.MAX_INTERVAL_TICKS)


func test_a_very_fast_body_cannot_stall_the_due_action_plan() -> void:
	var clock := TimelineClock.new()
	var fast := _loose_enemy("fast", 1e6, 0)
	var slow := _loose_enemy("slow", 1.0, 0)
	var plan := clock.due_action_plan([fast, slow], 0, 700, _arena.run_state)

	assert_int(plan.size()).is_less_equal(701)
	assert_int(plan.count(slow)).is_equal(1)
	var last := fast.next_at
	for _step in 10:
		clock.advance(fast)
		assert_int(fast.next_at).is_greater(last)
		last = fast.next_at


func test_a_manual_scheduler_keeps_advancing_with_a_very_fast_body() -> void:
	var clock := TimelineClock.new()
	var fast := _loose_enemy("fast", 1e6, 0)
	var slow := _loose_enemy("slow", 1.0, 0)
	var slow_acted := false
	for _step in 1000:
		var body := fast if fast.next_at <= slow.next_at else slow
		var before := body.next_at
		clock.advance(body)
		assert_int(body.next_at).is_greater(before)
		if body == slow:
			slow_acted = true
	assert_bool(slow_acted).is_true()
	assert_int(slow.next_at).is_greater(0)


func test_a_bad_speed_is_refused_and_falls_back_to_one() -> void:
	var body: EnemySquare = auto_free(TestSupport.make_enemy("bad"))
	for value: float in [0.0, -1.0, INF, -INF, NAN]:
		await (
			assert_error(func() -> void: body.speed = value)
			. is_push_error("actor: speed %s is not a positive finite number, using 1.0" % value)
		)
		assert_float(body.speed).is_equal(1.0)


func test_a_valid_speed_assignment_is_kept() -> void:
	var body: EnemySquare = auto_free(TestSupport.make_enemy("good"))
	for value: float in [0.5, 2.0, 1400.0]:
		body.speed = value
		assert_float(body.speed).is_equal(value)


func test_a_refused_speed_leaves_the_base_interval() -> void:
	var body: EnemySquare = auto_free(TestSupport.make_enemy("refused"))
	await (
		assert_error(func() -> void: body.speed = 0.0)
		. is_push_error("actor: speed 0.0 is not a positive finite number, using 1.0")
	)
	assert_int(TimelineClock.interval(body)).is_equal(TimelineClock.BASE_INTERVAL_TICKS)


func test_beat_playback_floors_at_one_tick_for_a_very_fast_hostile() -> void:
	var enemy := _add_enemy(_arena, "husk:1", Vector2(40.0, 0.0))
	assert_int(_arena.turn_controller.beat_playback_duration_ms(_player)).is_equal(
		TimelineClock.BASE_INTERVAL_TICKS
	)
	enemy.speed = 1e6
	assert_int(_arena.turn_controller.beat_playback_duration_ms(_player)).is_equal(1)


## A fresh fight on `_SEED` against two bodies the floor spawner made, and the events
## of the player's first two decisions, one list each.
func _spawned_speed_fight() -> Dictionary:
	EventSink.clear()
	var arena := _make_fight_arena()
	var player := _add_player(arena)
	player.hp_max = 1.0e6
	player.hp = player.hp_max
	var spawner := arena.floor_spawner
	var fast := spawner.spawn_enemy(Vector2(40.0, 0.0), 0, "enemy:fast", "husk", {"speed": 1.5})
	var even := spawner.spawn_enemy(Vector2(-40.0, 0.0), 0, "enemy:even", "pikeman", {"speed": 1.0})
	var opening := {
		"next_at": [fast.next_at, even.next_at],
		"intervals": [TimelineClock.interval(fast), TimelineClock.interval(even)],
	}
	arena.turn_controller.begin_battle(player)
	var beats: Array = []
	for _beat: int in 2:
		player.verb_controller.resolve("observe", {"target": fast})
		beats.append(_take_events())
	arena.turn_controller.enabled = false
	return opening.merged({"beats": beats})


func _verbs_by(events: Array, actor_id: String) -> Array:
	var verbs: Array = []
	for event: Array in events:
		if event[0] == actor_id:
			verbs.append(event[1])
	return verbs


func _loose_enemy(actor_id: String, speed: float, next_at: int) -> EnemySquare:
	var enemy: EnemySquare = auto_free(TestSupport.make_enemy(actor_id))
	enemy.speed = speed
	enemy.next_at = next_at
	return enemy


func _take_events() -> Array:
	var taken: Array = []
	for event: Dictionary in EventSink.events():
		taken.append([str(event["actor"]), str(event["verb"]), str(event["outcome"])])
	EventSink.clear()
	return taken


func _make_fight_arena() -> Arena:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	arena.turn_controller.enabled = true
	arena.run_state.run_seed = _SEED
	return arena


func _add_player(arena: Arena) -> PlayerActor:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	player.global_position = Vector2.ZERO
	return player


func _add_enemy(arena: Arena, actor_id: String, at: Vector2) -> EnemySquare:
	return auto_free(TestSupport.add_enemy_to_arena(arena, actor_id, at))


func _hostile_group(archetype: String, speed: float, count: int) -> Array[EnemySquare]:
	var members := TestSupport.add_hostile_group(
		_arena, archetype, speed, count, Vector2(40.0, 0.0)
	)
	for member: EnemySquare in members:
		auto_free(member)
	return members
