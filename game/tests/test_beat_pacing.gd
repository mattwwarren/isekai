extends GdUnitTestSuite

## D-PACE: a beat plays back at the pace of the fastest body present, and that
## pace is read beside resolution, never through it. The same fight resolves to
## the same events whether or not a faster body is standing in the room.

const _SEED := 20260927


func before_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()


func after_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


func test_playback_scales_with_the_fastest_body_present() -> void:
	var arena := _make_fight_arena()
	var player := _add_player(arena)
	var strip: TurnStrip = auto_free(TurnStrip.new())
	strip.arena = arena
	strip.player = player
	add_child(strip)
	_hostile_group(arena, "husk", 1.0, 3, Vector2(40.0, 0.0))
	var turns := arena.turn_controller

	assert_float(turns.fastest_speed_present(player)).is_equal_approx(player.speed, 0.0001)
	var normal_duration := turns.beat_playback_duration_ms(player)

	var fast: EnemySquare = _hostile_group(arena, "pacer", 2.0, 1, Vector2(180.0, 0.0))[0]

	assert_float(turns.fastest_speed_present(player)).is_equal_approx(fast.speed, 0.0001)
	assert_int(TimelineClock.interval(fast)).is_less(TimelineClock.interval(player))
	assert_int(turns.beat_playback_duration_ms(player)).is_less(normal_duration)

	turns.begin_battle(player)
	player.verb_controller.resolve("dodge", {})
	assert_int(strip.playback_duration_ms()).is_equal(TimelineClock.interval(fast))
	strip._process(float(strip.playback_duration_ms()) / 2000.0)
	assert_float(strip.playback_elapsed_ms()).is_less(strip.playback_duration_ms())
	strip._process(float(strip.playback_duration_ms()) / 2000.0)
	assert_float(strip.playback_elapsed_ms()).is_equal_approx(
		float(strip.playback_duration_ms()), 0.001
	)


## Resolution does not read pacing: the fodder's own verb/outcome sequence is the
## same with and without a faster pacer present, while the pace itself differs.
## The pacer stands out of strike range so it never lands a blow that would
## change the player's state between the two runs.
func test_resolved_event_sequence_is_identical_regardless_of_pacing() -> void:
	var unpaced := _fodder_fight(false)
	var paced := _fodder_fight(true)

	assert_array(unpaced["fodder"]).is_not_empty()
	assert_array(paced["fodder"]).is_equal(unpaced["fodder"])
	assert_float(paced["fastest"]).is_greater(unpaced["fastest"])
	assert_int(paced["interval"]).is_less(unpaced["interval"])


func _fodder_fight(with_pacer: bool) -> Dictionary:
	EventSink.clear()
	var arena := _make_fight_arena()
	var player := _add_player(arena)
	var fodder := _hostile_group(arena, "husk", 1.0, 12, Vector2(40.0, 0.0))
	var fastest_body: Actor = player
	if with_pacer:
		fastest_body = _hostile_group(arena, "pacer", 2.0, 1, Vector2(180.0, 0.0))[0]
	var turns := arena.turn_controller
	turns.begin_battle(player)
	var fastest := turns.fastest_speed_present(player)
	player.verb_controller.resolve("observe", {"target": fodder[0]})
	var sequence: Array = []
	for event: Dictionary in EventSink.events():
		if str(event["actor"]).begins_with("husk:"):
			sequence.append([str(event["verb"]), str(event["outcome"])])
	EventSink.clear()
	turns.enabled = false
	return {
		"fodder": sequence,
		"fastest": fastest,
		"interval": TimelineClock.interval(fastest_body),
	}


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


func _hostile_group(
	arena: Arena, archetype: String, speed: float, count: int, at: Vector2
) -> Array[EnemySquare]:
	var members := TestSupport.add_hostile_group(arena, archetype, speed, count, at)
	for member: EnemySquare in members:
		auto_free(member)
	return members
