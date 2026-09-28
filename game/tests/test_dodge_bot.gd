extends GdUnitTestSuite

# The C6 loop's scripted player. It has to read a tell and roll, punish the gap
# between tells, and do both the same way twice for a given seed — otherwise a
# failing CI loop run is not reproducible and the whole end-to-end gate becomes
# a coin toss.
#
# Driven a frame at a time through `step()` rather than by a running SceneTree,
# the same split `EnemySquare.tick()` uses: the decision is testable without a
# multiplayer peer, a floor, or a real 900ms tell.

## Comfortably inside strike range (64px) once both 24px bodies are accounted
## for, so "in range" is a fact of the fixture rather than of the arithmetic.
const IN_REACH_PX := 40.0
## Outside strike range but inside the bot's perception, which is what makes the
## approach run at all. Applied on both axes so the two are exactly tied, which
## is the one case the seeded generator decides.
const OUT_OF_REACH_PX := 200.0
const DETERMINISM_FRAMES := 120
var _player: PlayerActor
var _enemy: EnemySquare
var _bot: DodgeBot


func before_test() -> void:
	_assert_no_action_is_still_held()
	EventSink.clear()
	_player = auto_free(TestSupport.make_player())
	add_child(_player)
	_enemy = auto_free(TestSupport.make_enemy())
	add_child(_enemy)
	_enemy.global_position = _player.global_position + Vector2(IN_REACH_PX, 0.0)
	_bot = auto_free(_make_bot(_player))


func after_test() -> void:
	for action in DodgeBot.PRESSABLE_ACTIONS:
		Input.action_release(action)
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


## The guard for the release above: the leak this suite once shipped was silent
## here and only surfaced as a body drifting in an unrelated suite, so the frame
## a held action survives a test is the frame this says so.
func _assert_no_action_is_still_held() -> void:
	for action in DodgeBot.PRESSABLE_ACTIONS:
		(
			assert_bool(Input.is_action_pressed(action))
			. override_failure_message("%s was left held by an earlier test" % action)
			. is_false()
		)


func _make_bot(actor: Actor, seed_value: int = 1) -> DodgeBot:
	var bot := DodgeBot.new()
	bot.actor = actor
	bot.seed_value = seed_value
	# Driven a frame at a time by the tests, so it must not also drive itself on
	# the frames gdUnit4 runs between them: every one of those would press an
	# action the suite never asked for and never sees released.
	bot.set_process(false)
	add_child(bot)
	return bot


## Winds `enemy`'s tell forward to `remaining_ms` before the blow lands.
func _wind_to(enemy: EnemySquare, remaining_ms: float, at: PlayerActor) -> void:
	enemy.begin_telegraph(0, at)
	enemy.tick((enemy.telegraph_params.ms_for_tier(0) - remaining_ms) / 1000.0)


func test_it_rolls_when_the_swing_is_about_to_land() -> void:
	_wind_to(_enemy, DodgeBot.DODGE_LEAD_MS - 20.0, _player)

	assert_str(_bot.choose_action()).is_equal("dodge")


## A roll at the top of the tell burns 22 mana and its i-frames are long
## closed by the time the blade arrives — and it would leave most of a second
## before the answering strike, which is outside `dodge_then_strike`'s window.
func test_it_does_not_roll_at_the_top_of_the_tell() -> void:
	_enemy.begin_telegraph(0, _player)

	assert_str(_bot.choose_action()).is_not_equal("dodge")


## `is_telegraphing_at` is asked about this bot's own body, not about the square:
## a tell aimed elsewhere is somebody else's problem and this one keeps hitting.
func test_it_ignores_a_tell_aimed_at_somebody_else() -> void:
	var bystander: PlayerActor = auto_free(TestSupport.make_player("player:bystander"))
	add_child(bystander)
	_wind_to(_enemy, DodgeBot.DODGE_LEAD_MS - 20.0, bystander)

	assert_str(_bot.choose_action()).is_equal("strike")


func test_it_strikes_the_gap_between_tells() -> void:
	assert_int(_enemy.state).is_equal(EnemySquare.State.IDLE)

	assert_str(_bot.choose_action()).is_equal("strike")


func test_it_neither_rolls_nor_strikes_with_nothing_in_reach() -> void:
	_enemy.global_position = _player.global_position + Vector2(OUT_OF_REACH_PX, 0.0)

	assert_str(_bot.choose_action()).is_equal("")


## A killed square stays in the arena at zero hp, so a bot that did not skip
## corpses would stand next to one for the rest of the run instead of asking for
## a fresh partner.
func test_a_corpse_is_not_something_to_fight() -> void:
	_enemy.hp = 0.0

	assert_object(_bot.nearest_enemy()).is_null()


func test_it_closes_on_a_square_it_cannot_reach_yet() -> void:
	_enemy.global_position = _player.global_position + Vector2(OUT_OF_REACH_PX, 0.0)

	assert_str(_bot.step()).is_equal("move_right")


## A verb pressed while its cooldown runs is a verb refused: the bot reads the
## same gate the authority applies, in the body's own turns (D-COOLDOWN), rather
## than counting physics frames of its own.
func test_a_verb_on_cooldown_is_not_chosen_until_the_body_has_taken_its_turns() -> void:
	_player.verb_controller.verb_params.strike.cooldown_turns = 2
	_player.verb_controller.resolve("strike", {"target": _enemy})

	assert_str(_bot.choose_action()).is_equal("")

	_player.verb_controller.resolve("observe", {"target": _enemy})

	assert_str(_bot.choose_action()).is_equal("strike")


## Same seed, same sequence — including the seeded axis tie-break, which is why
## the square sits on the diagonal here rather than straight ahead.
func test_two_runs_with_the_same_seed_press_the_same_sequence() -> void:
	var diagonal := Vector2(OUT_OF_REACH_PX, OUT_OF_REACH_PX)
	_enemy.global_position = _player.global_position + diagonal
	var second_player: PlayerActor = auto_free(TestSupport.make_player("player:second"))
	add_child(second_player)
	# Parked far enough away that neither pair is inside the other's perception,
	# so each bot can only be reading its own square.
	second_player.global_position = _player.global_position + Vector2(8000.0, 0.0)
	var second_enemy: EnemySquare = auto_free(TestSupport.make_enemy("enemy:second"))
	add_child(second_enemy)
	second_enemy.global_position = second_player.global_position + diagonal
	var second_bot: DodgeBot = auto_free(_make_bot(second_player, _bot.seed_value))

	var first_sequence: Array[String] = []
	var second_sequence: Array[String] = []
	for frame in DETERMINISM_FRAMES:
		first_sequence.append(_bot.step())
		second_sequence.append(second_bot.step())

	assert_array(first_sequence).is_equal(second_sequence)
	assert_bool(first_sequence.has("move_down") and first_sequence.has("move_right")).is_true()


func test_it_reads_an_existing_floor_spawn_without_inventing_a_sparring_partner() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var path := "%s/fixtures/floor/valid/01_basic.json" % ContractLoader.contract_dir()
	var doc := TestSupport.make_floor_doc(path)
	arena.build_floor(doc)

	var player: PlayerActor = auto_free(TestSupport.make_player("player:floor"))
	arena.actors.add_child(player, true)
	player.global_position = arena.floor_state.room_centers["room:0"]
	var bot: DodgeBot = auto_free(_make_bot(player))
	var enemies_before := _enemy_count(arena)

	var enemy := bot.nearest_enemy()
	assert_object(enemy).is_not_null()
	if enemy == null:
		return
	assert_bool(String(enemy.actor_id).begins_with("enemy:room:")).is_true()
	bot.step()

	assert_int(_enemy_count(arena)).is_equal(enemies_before)
	assert_bool(_has_actor_id(arena, "enemy:sparring")).is_false()


func _enemy_count(arena: Arena) -> int:
	var count := 0
	for child in arena.actors.get_children():
		if child is EnemySquare:
			count += 1
	return count


func _has_actor_id(arena: Arena, actor_id: String) -> bool:
	for child in arena.actors.get_children():
		if child is Actor and String((child as Actor).actor_id) == actor_id:
			return true
	return false
