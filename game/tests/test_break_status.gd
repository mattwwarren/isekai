extends GdUnitTestSuite

# #863: a hijacked player body gave no sign that its input was ignored. The
# downing-cost hijack (D-RATCHET, #376) stands the body up as a D-SOCIAL break,
# and the authority drives it through that break for its whole duration — but the
# only things on screen were a white dot over the bars and, out of combat, a body
# that did not move at all.
#
# This suite covers what now reads on the player's own screen: the `BreakStatus`
# line (cause, state and the turns left on the run clock), the hijack's own badge
# colour, and the banner that no longer calls the player an NPC. Its last section
# covers the finding behind the stationary body — a run-clock stall out of combat —
# which #871 fixed: a player's break ends as soon as no hostile is in reach.
#
# No test here hits a model (D-LLM).

const _DT := 1.0 / 60.0
const _POSITION_EPSILON := 1.0
## A break long enough that nothing in a case expires unless the case expires it:
## ten turns at a speed-1.0 body's 700-tick interval.
const _TEN_TURNS_TICKS := 7000
## Well past any reach, so a hostile there is never in the player's fight, and far
## off screen.
const _DOWNER_AT := Vector2(2000.0, 0.0)
const _DOWNER_ID := "enemy:downer"
## Where the blocked-step case stands the player, clear of the origin.
const _BLOCKED_PLAYER_AT := Vector2(400.0, 0.0)

## The copy, restated here rather than read back off `SocialParams` or
## `BreakStatus`, so a reworded line fails this suite instead of grading itself
## against its own mistake (`test_break_legibility.gd` does the same).
const _EXPECTED_HIJACK_CAUSE := "your will ran out when you went down"
const _EXPECTED_SOOTHE_CAUSE := "soothe broke your will"
const _EXPECTED_BARE_CAUSE := "your will broke"
const _EXPECTED_STATE_PHRASES := {
	"yield": "standing still",
	"flee": "fleeing",
	"extract": "fleeing",
	"betray": "turning on the nearest body",
	"follow": "following",
}
const _EXPECTED_OTHER_STATE_PHRASE := "being driven"
const _EXPECTED_HIJACK_BANNER := "Your body is no longer yours"
## Tick 0, a follow hijack of 60000 ticks, a 700-tick interval: 86 turns. A
## literal, not the production expression.
const _EXPECTED_FIRST_STATUS := (
	"Not your move: your will ran out when you went down" + " — following — 86 turns left"
)
## The two phrases a hijack banner must never carry on a player body.
const _NOT_IN_HIJACK_BANNER: Array[String] = ["follows you", "NPC"]

var _arena: Arena
var _player: PlayerActor
var _status: BreakStatus
var _strip: TurnStrip


func before_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	# A bare test arena never runs FloorLoader; the player's own physics tick holds
	# every body still until a floor is loaded.
	_arena._floor_loaded = true
	TestSupport.set_tick(_arena, 0)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	_status = _player.screens.break_status()
	_strip = _player.get_node_or_null("TurnStripLayer/TurnStrip") as TurnStrip


func after_test() -> void:
	Input.action_release("move_left")
	EventSink.clear()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


# --- The status line ---------------------------------------------------------


func test_a_hijacked_body_shows_the_hud_state_with_cause_state_and_turns_left() -> void:
	TestSupport.hijack(_player)
	_status._process(0.0)

	(
		assert_bool(_status.visible)
		. override_failure_message("a hijacked body showed no status line")
		. is_true()
	)
	assert_str(_status.prompt_text()).is_equal(_EXPECTED_FIRST_STATUS)


func test_turns_left_counts_down_on_the_run_clock_and_rounds_up() -> void:
	TestSupport.hijack(_player)
	var until := _player.will_break_until_ms

	TestSupport.set_tick(_arena, 700)
	_status._process(0.0)
	assert_str(_status.prompt_text()).ends_with("— 85 turns left")

	TestSupport.set_tick(_arena, until - 1)
	_status._process(0.0)
	assert_str(_status.prompt_text()).ends_with("— 1 turn left")

	assert_int(SocialParams.turns_left(60000, 0, 700)).is_equal(86)
	(
		assert_int(SocialParams.turns_left(59999, 0, 700))
		. override_failure_message("a part-turn left must round up, not truncate")
		. is_equal(86)
	)
	assert_int(SocialParams.turns_left(1400, 0, 700)).is_equal(2)
	assert_int(SocialParams.turns_left(1401, 0, 700)).is_equal(3)
	assert_int(SocialParams.turns_left(700, 0, 700)).is_equal(1)
	assert_int(SocialParams.turns_left(0, 0, 700)).is_equal(0)
	assert_int(SocialParams.turns_left(700, 1400, 700)).is_equal(0)
	(
		assert_int(SocialParams.turns_left(3, 0, 0))
		. override_failure_message("a zero interval reads as one tick per turn")
		. is_equal(3)
	)


func test_hud_and_badge_both_end_on_the_tick_the_break_ends() -> void:
	TestSupport.hijack(_player)
	var until := _player.will_break_until_ms
	await _settle()

	TestSupport.set_tick(_arena, until - 1)
	_status._process(0.0)
	assert_bool(_status.visible).is_true()
	assert_object(_player.verb_telegraph_component.active_break_marker()).is_not_null()

	TestSupport.set_tick(_arena, until)
	_status._process(0.0)
	(
		assert_bool(_status.visible)
		. override_failure_message("the status line outlived the break's deadline")
		. is_false()
	)
	await _settle()
	(
		assert_object(_player.verb_telegraph_component.active_break_marker())
		. override_failure_message("the badge outlived the break's deadline")
		. is_null()
	)


func test_a_verb_break_on_a_player_names_the_verb_and_keeps_that_verbs_colour() -> void:
	_player.last_social_verb = "soothe"
	_player.enter_break_state(SocialParams.FOLLOW_STATE, _TEN_TURNS_TICKS)
	_status._process(0.0)

	assert_str(_status.prompt_text()).is_equal(
		"Not your move: %s — following — 10 turns left" % _EXPECTED_SOOTHE_CAUSE
	)
	await _settle()
	var marker := _player.verb_telegraph_component.active_break_marker()
	assert_object(marker).is_not_null()
	if marker == null:
		return
	TestSupport.assert_color(
		self,
		marker.color,
		_player.feedback_params.social_color("soothe"),
		"a soothe break on a player keeps soothe's own colour"
	)


func test_every_break_state_shows_the_hud_not_only_the_standing_two() -> void:
	for state: String in ["yield", "flee", "extract", "betray", "follow"]:
		# Isolate the iterations: with the break left, the telegraph's
		# previous-deadline tracker drops back to 0, so the next entry reads as a
		# rise and announces.
		_player._leave_break_state()
		await _settle()
		_player.enter_break_state(state, _TEN_TURNS_TICKS, SocialParams.CAUSE_HIJACK)
		_status._process(0.0)

		(
			assert_bool(_status.visible)
			. override_failure_message("a %s break showed no status line" % state)
			. is_true()
		)
		(
			assert_str(_status.prompt_text())
			. override_failure_message("a %s break read %s" % [state, _status.prompt_text()])
			. contains(" — %s — " % _EXPECTED_STATE_PHRASES[state])
		)
		await _settle()
		var marker := _player.verb_telegraph_component.active_break_marker()
		if state in ["yield", "follow"]:
			(
				assert_object(marker)
				. override_failure_message("a %s break left no badge" % state)
				. is_not_null()
			)
		else:
			(
				assert_object(marker)
				. override_failure_message("a %s break left a badge" % state)
				. is_null()
			)


func test_the_status_line_never_reads_blank() -> void:
	assert_str(SocialParams.cause_phrase("", "")).is_equal(_EXPECTED_BARE_CAUSE)

	_player.enter_break_state(SocialParams.YIELD_STATE, _TEN_TURNS_TICKS)
	_status._process(0.0)

	assert_str(_status.prompt_text()).is_equal(
		"Not your move: %s — standing still — 10 turns left" % _EXPECTED_BARE_CAUSE
	)


func test_no_break_means_no_hud() -> void:
	_status._process(0.0)

	(
		assert_bool(_status.visible)
		. override_failure_message("an unbroken body showed a break status line")
		. is_false()
	)


func test_local_player_gets_the_status_surface() -> void:
	assert_object(_player.screens.break_status()).is_not_null()
	assert_object(_strip).is_not_null()


func test_the_status_line_clears_the_turn_strip_when_both_show() -> void:
	TestSupport.hijack(_player)
	_strip._process(0.0)
	_status._process(0.0)
	assert_bool(_strip.visible).is_false()
	(
		assert_float(_status._label.position.y)
		. override_failure_message("with the strip hidden the line sits at TOP_PX")
		. is_equal_approx(BreakStatus.TOP_PX, 0.001)
	)

	_player.turn_idle_protected = true
	_strip._process(0.0)
	_status._process(0.0)

	assert_str(_strip.away_text()).is_equal(TurnStrip.AWAY_SELF_TEXT)
	(
		assert_float(_strip.panel_bottom_px())
		. override_failure_message("the strip's panel did not show, so the case is vacuous")
		. is_greater(TurnStrip.PANEL_MARGIN_PX)
	)
	(
		assert_float(_status._label.position.y)
		. override_failure_message("the status line overlaps the turn strip's panel")
		. is_greater_equal(_strip.panel_bottom_px() + BreakStatus.STRIP_GAP_PX)
	)
	_player.turn_idle_protected = false


# --- The badge, the banner and the cause --------------------------------------


func test_the_hijack_badge_is_the_defined_hijack_colour_not_white() -> void:
	TestSupport.hijack(_player)
	await _settle()

	var marker := _player.verb_telegraph_component.active_break_marker()
	assert_object(marker).is_not_null()
	if marker == null:
		return
	var params := _player.feedback_params
	TestSupport.assert_color(
		self, marker.color, params.hijack_color, "a hijack's badge reads in the hijack colour"
	)
	assert_bool(marker.color.is_equal_approx(Color.WHITE)).is_false()
	for verb: String in ["persuade", "intimidate", "deceive", "soothe"]:
		(
			assert_bool(marker.color.is_equal_approx(params.social_color(verb)))
			. override_failure_message("the hijack colour is %s's colour" % verb)
			. is_false()
		)


func test_the_hijack_banner_does_not_call_the_player_an_npc() -> void:
	TestSupport.hijack(_player)
	await _settle()

	var banner: Label = null
	for label in DamageNumbers.live_labels():
		for phrase: String in _NOT_IN_HIJACK_BANNER:
			(
				assert_str(label.text)
				. override_failure_message("a hijack banner read %s" % label.text)
				. not_contains(phrase)
			)
		if label.text == _EXPECTED_HIJACK_BANNER:
			banner = label
	(
		assert_object(banner)
		. override_failure_message("a hijack floated no banner reading its own line")
		. is_not_null()
	)


func test_cause_is_set_by_a_hijack_and_cleared_when_the_break_ends() -> void:
	TestSupport.hijack(_player)
	assert_str(_player.will_break_cause).is_equal(SocialParams.CAUSE_HIJACK)

	_expire_break()
	_player.verb_controller._physics_process(_DT)
	assert_str(_player.will_break_state).is_empty()
	(
		assert_str(_player.will_break_cause)
		. override_failure_message("the hijack cause outlived its break")
		. is_empty()
	)

	TestSupport.hijack(_player)
	assert_str(_player.will_break_cause).is_equal(SocialParams.CAUSE_HIJACK)
	_player.enter_break_state(SocialParams.YIELD_STATE, _TEN_TURNS_TICKS)
	(
		assert_str(_player.will_break_cause)
		. override_failure_message("a verb break over a live hijack kept the hijack cause")
		. is_empty()
	)


func test_break_color_is_the_verbs_colour_unless_the_cause_is_a_hijack() -> void:
	var params := _player.feedback_params
	TestSupport.assert_color(
		self,
		params.break_color("", "persuade"),
		params.social_color("persuade"),
		"a verb break reads in the verb's own colour"
	)
	(
		assert_bool(params.break_color(SocialParams.CAUSE_HIJACK, "").is_equal_approx(Color.WHITE))
		. is_false()
	)
	(
		assert_bool(params.social_color("").is_equal_approx(Color.WHITE))
		. override_failure_message("social_color's no-verb fallback stays white")
		. is_true()
	)


func test_state_phrase_names_every_break_state_and_a_fallback() -> void:
	for state: String in _EXPECTED_STATE_PHRASES:
		assert_str(SocialParams.state_phrase(state)).is_equal(_EXPECTED_STATE_PHRASES[state])
	assert_str(SocialParams.state_phrase("")).is_equal(_EXPECTED_OTHER_STATE_PHRASE)
	assert_str(SocialParams.state_phrase("dance")).is_equal(_EXPECTED_OTHER_STATE_PHRASE)


func test_cause_phrase_and_banner_text_read_the_pinned_copy() -> void:
	assert_str(SocialParams.cause_phrase(SocialParams.CAUSE_HIJACK, "")).is_equal(
		_EXPECTED_HIJACK_CAUSE
	)
	assert_str(SocialParams.cause_phrase("", "soothe")).is_equal(_EXPECTED_SOOTHE_CAUSE)
	assert_str(SocialParams.cause_phrase("", "")).is_equal(_EXPECTED_BARE_CAUSE)
	assert_str(SocialParams.banner_text(SocialParams.CAUSE_HIJACK)).is_equal(
		_EXPECTED_HIJACK_BANNER
	)
	assert_str(SocialParams.banner_text("")).is_empty()


# --- #871: a broken player body out of combat recovers ---


## #871 (option (c), D-SOCIAL): a downing from the body's own mana self-bleed has
## no downer but itself, so nothing hijacks it. The ordinary downed panel owns the
## body, and no break state is left holding a null follow target.
func test_a_self_downed_body_is_not_hijacked_and_the_stall_is_fixed() -> void:
	var params := _player.downed_panel_params
	params.downing_break_hijack_chance = 1.0
	params.downing_will_cost_base = _player.will_max
	params.downing_will_cost_cap = _player.will_max
	_player.hp_max = TestSupport.ROOMY_CEILING
	_player.hp = TestSupport.ROOMY_CEILING

	_player.take_damage(1.0e6, _player.actor_id)

	_status._process(0.0)
	assert_str(_player.will_break_state).is_empty()
	assert_bool(_player.is_will_broken()).is_false()
	assert_bool(_player.is_dead).is_false()
	assert_bool(_player.is_downed).is_true()
	assert_str(_player.downed_by).is_equal(_player.actor_id)
	assert_str(_player.attention_id).is_empty()
	assert_bool(_status.visible).is_false()


## #871: a far, reachable downer out of combat no longer stalls the body. The
## break ends on the next authority tick, with the clock never having moved, so it
## was the fight ending that released the body and not the deadline.
func test_a_hijack_with_a_far_target_out_of_combat_ends_at_once_with_the_stall_fixed() -> void:
	_add_downer_out_of_reach()
	TestSupport.hijack(_player, _DOWNER_ID)
	_arena.turn_controller.enabled = true
	assert_bool(_arena.turn_controller.is_combat_for(_player)).is_false()
	var start_tick := _arena.turn_controller.current_tick
	_status._process(0.0)
	assert_bool(_status.visible).is_true()

	_player.verb_controller._physics_process(_DT)

	_status._process(0.0)
	(
		assert_str(_player.will_break_state)
		. override_failure_message("the break outlived the fight it was part of")
		. is_empty()
	)
	assert_bool(_status.visible).is_false()
	assert_int(_arena.turn_controller.current_tick).is_equal(start_tick)


## #871: a step blocked by a body costs no clock out of combat, and used to hold
## the break forever. The authority tick now releases the body anyway.
func test_a_hijack_with_a_blocked_step_out_of_combat_releases_the_body_with_the_stall_fixed(
) -> void:
	_add_downer_out_of_reach()
	# Off the origin: `add_static_blocker` places its body after it enters the tree,
	# so for one physics step a ghost of it stands at the origin, and a player
	# standing there would be pushed out of it before the case begins.
	_player.global_position = _BLOCKED_PLAYER_AT
	_player.collision_mask = PhysicsLayers.ACTOR_AND_WALL
	auto_free(
		TestSupport.add_static_blocker(
			_arena, _player.global_position + Vector2(PlayerActor.TURN_MOVE_STEP_PX, 0.0)
		)
	)
	# The blocker must be in the physics space before the hijack: once the break is
	# set the player's own physics tick runs the driver, which takes its one latched
	# step and would leave the explicit ticks below vacuous.
	await TestSupport.advance_one_physics_frame(self)
	assert_vector(_player.global_position).is_equal_approx(
		_BLOCKED_PLAYER_AT, Vector2(_POSITION_EPSILON, _POSITION_EPSILON)
	)
	TestSupport.hijack(_player, _DOWNER_ID)
	_arena.turn_controller.enabled = true
	assert_bool(_arena.turn_controller.is_combat_for(_player)).is_false()
	var start := _player.global_position
	var start_tick := _arena.turn_controller.current_tick

	PlayerBreakDriver.tick(_player)

	# Not vacuous: the driver did take its step, and the body in the way cut it short.
	(
		assert_float(_player.global_position.distance_to(start))
		. override_failure_message("the blocked step walked through the body in the way")
		. is_less(PlayerActor.TURN_MOVE_STEP_PX)
	)
	assert_float(_player.global_position.distance_to(start)).is_greater(0.0)

	_player.verb_controller._physics_process(_DT)

	_status._process(0.0)
	assert_str(_player.will_break_state).is_empty()
	assert_bool(_status.visible).is_false()
	assert_int(_arena.turn_controller.current_tick).is_equal(start_tick)


## #871: a downer already inside follow range held the body still, and out of
## combat the clock never moved. The break now ends when no hostile is in reach.
func test_a_hijack_with_the_target_in_follow_range_out_of_combat_ends_with_the_stall_fixed(
) -> void:
	var npc: NPCSquare = auto_free(TestSupport.add_npc_to_arena(_arena, "npc:downer", Vector2.ZERO))
	TestSupport.place_at_edge_gap(_player, npc, 8.0)
	TestSupport.hijack(_player, "npc:downer")
	_arena.turn_controller.enabled = true
	assert_bool(_arena.turn_controller.is_combat_for(_player)).is_false()
	assert_object(_player._attention_target()).is_same(npc)

	_player.verb_controller._physics_process(_DT)

	assert_str(_player.will_break_state).is_empty()
	assert_bool(_player.is_will_broken()).is_false()


## #871, the ticket's acceptance: a hijacked player body out of combat regains
## control by the end of the break, not when the clock reaches the deadline. A
## hostile in reach leaves the break alone (combat still passes the broken turn);
## once it is out of reach the break ends and the player's own input steps again.
func test_a_hijacked_body_out_of_combat_regains_control_by_the_end_of_the_break() -> void:
	# Left of the downer, so the step the player takes below walks away from the
	# downer's old position: a body moved after `add_child` leaves a ghost there
	# until the next physics step, and the player's mask includes ACTOR.
	var downer: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(_arena, _DOWNER_ID, Vector2(40.0, 0.0))
	)
	downer.set_physics_process(false)
	_arena.turn_controller.enabled = true
	TestSupport.hijack(_player, _DOWNER_ID)
	assert_bool(_arena.turn_controller.is_combat_for(_player)).is_true()

	_player.verb_controller._physics_process(_DT)

	(
		assert_str(_player.will_break_state)
		. override_failure_message("a break with a hostile in reach must be left to combat")
		. is_not_empty()
	)
	downer.global_position = _DOWNER_AT
	assert_bool(_arena.turn_controller.is_combat_for(_player)).is_false()
	var until := _player.will_break_until_ms

	# No physics-frame await in the loop: the player's own tick would run too, and
	# could end the break for a reason other than the authority tick under test.
	for _tick: int in 5:
		PlayerBreakDriver.tick(_player)
		_player.verb_controller._physics_process(_DT)

	_status._process(0.0)
	assert_str(_player.will_break_state).is_empty()
	assert_bool(_player.is_will_broken()).is_false()
	assert_bool(_status.visible).is_false()
	(
		assert_int(Arena.now_tick_of(_player))
		. override_failure_message("the break ended by the clock reaching its deadline")
		. is_less(until)
	)

	Input.action_press("move_left")
	var start := _player.global_position
	_player._physics_process(_DT)
	_player.movement_component._physics_process(_DT)

	(
		assert_vector(_player.global_position)
		. override_failure_message("the player's own input did not move the body after the break")
		. is_equal_approx(
			start + Vector2.LEFT * PlayerActor.TURN_MOVE_STEP_PX,
			Vector2(_POSITION_EPSILON, _POSITION_EPSILON)
		)
	)


# --- Helpers -----------------------------------------------------------------


## Three frames, the same wait `test_break_legibility.gd` uses: the telegraph
## component diffs its fields in its own `_process`, which runs after the actor's.
func _settle() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().process_frame


## A hostile downer far outside any reach, so no fight starts. Placed *before* it
## enters the tree, as `test_player_break_state.gd`'s `_add_enemy` does: a body
## moved after `add_child` leaves a ghost of itself at the origin until the next
## physics step, and the player's first driven step would collide with it there.
func _add_downer_out_of_reach() -> EnemySquare:
	var downer: EnemySquare = auto_free(TestSupport.make_enemy(_DOWNER_ID))
	downer.position = _DOWNER_AT
	_arena.actors.add_child(downer, true)
	downer.set_physics_process(false)
	return downer


## The clock has reached the break's deadline — pulled in to now rather than the
## clock pushed out, as `test_player_break_state.gd`'s own `_expire_break` does.
func _expire_break() -> void:
	_player.will_break_until_ms = Arena.now_tick_of(_player)
