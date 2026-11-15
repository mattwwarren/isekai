extends GdUnitTestSuite

# Playtest round 1: the social radial had no face, and pressing a direction
# while it was held fired immediately — so a mis-tap was a spent verb rather
# than a menu you could back out of. It is an aim-and-release stick now: the
# wedge under the aim brightens, releasing fires it, and releasing on nothing
# cancels.
#
# The selection is a pure function of an input vector and the menu's own held
# state, kept apart from `Input` and from the RPC that carries the verb for the
# same reason `EnemySquare.tick()` is kept apart from `_physics_process` — a
# headless suite decides when the step runs, and there is no viewport to read
# the drawn wedges back out of.

var _player: PlayerActor
var _enemy: EnemySquare
var _arena: Arena


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_enemy = auto_free(TestSupport.make_enemy())
	_arena.actors.add_child(_enemy, true)
	_player.global_position = Vector2.ZERO
	_enemy.global_position = Vector2(60.0, 0.0)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_wedge_for_input_selects_persuade_intimidate_deceive_soothe_by_quadrant() -> void:
	var cases := {
		Vector2.UP: "persuade",
		Vector2.RIGHT: "intimidate",
		Vector2.DOWN: "deceive",
		Vector2.LEFT: "soothe",
		# A tie between the axes resolves vertical, so a diagonal still lands on
		# exactly one wedge rather than on whichever comparison ran first.
		Vector2(1.0, -1.0): "persuade",
		Vector2(0.9, -0.2): "intimidate",
	}
	for aim: Vector2 in cases:
		(
			assert_str(PlayerSocialAim.wedge_for_input(aim))
			. override_failure_message("aiming %s should select %s" % [str(aim), cases[aim]])
			. is_equal(cases[aim])
		)


func test_wedge_for_input_returns_empty_inside_the_dead_zone() -> void:
	(
		assert_str(PlayerSocialAim.wedge_for_input(Vector2(0.05, 0.0)))
		. override_failure_message("a barely-nudged stick is not an aim")
		. is_equal("")
	)
	assert_str(PlayerSocialAim.wedge_for_input(Vector2.ZERO)).is_equal("")


func test_holding_the_menu_updates_the_aimed_wedge_without_firing() -> void:
	_player.social_aim.menu_open = true

	(
		assert_str(_player.social_aim.update_aim(Vector2.RIGHT))
		. override_failure_message("a held menu must never fire — that is what release is for")
		. is_equal("")
	)
	assert_str(_player.social_aim.aimed_wedge()).is_equal("intimidate")
	assert_bool(_player.social_aim.is_menu_visible()).is_true()

	# Re-aiming inside the same hold is how a mis-tap gets taken back.
	_player.social_aim.update_aim(Vector2.LEFT)
	assert_str(_player.social_aim.aimed_wedge()).is_equal("soothe")
	assert_array(EventSink.events()).is_empty()


func test_releasing_the_menu_on_a_wedge_fires_that_verb() -> void:
	var before_will := _enemy.will
	_player.social_aim.menu_open = true
	_player.social_aim.update_aim(Vector2.RIGHT)

	_player.social_aim.menu_open = false
	var fired := _player.social_aim.update_aim(Vector2.ZERO)
	(
		assert_str(fired)
		. override_failure_message("releasing on a wedge should hand back that wedge's verb")
		. is_equal("intimidate")
	)
	(
		assert_str(_player.social_aim.aimed_wedge())
		. override_failure_message("a fired wedge has to clear, or the next release repeats it")
		. is_equal("")
	)

	# The wedge is only a name until something resolves it, so the case follows
	# it through to the effect the verb actually has.
	_player.verb_controller.resolve(fired, {"target": _enemy})
	(
		assert_float(before_will - _enemy.will)
		. override_failure_message("the wedge's verb never cost the target any will")
		. is_greater(0.0)
	)


func test_releasing_the_menu_on_no_wedge_cancels() -> void:
	_player.social_aim.menu_open = true
	_player.social_aim.update_aim(Vector2(0.05, 0.0))
	assert_str(_player.social_aim.aimed_wedge()).is_equal("")

	_player.social_aim.menu_open = false
	(
		assert_str(_player.social_aim.update_aim(Vector2.ZERO))
		. override_failure_message(
			"releasing without an aim is how a mis-opened menu is backed out"
		)
		. is_equal("")
	)
	assert_array(EventSink.events()).is_empty()


func test_every_wedge_names_a_real_social_verb() -> void:
	for verb: String in PlayerSocialAim.WEDGE_ANGLES:
		(
			assert_object(_player.verb_controller.verb_params.get_spec(verb))
			. override_failure_message("the radial offers %s, which is not a verb" % verb)
			. is_not_null()
		)


## Every wedge draws the will hue (RFC 0018 H4): at full alpha while aimed and at the dim alpha
## otherwise. The four are told apart by position and by the verb label `_draw_label` writes, so
## each wedge verb has to be a real, distinctly named verb rather than a colour.
func test_each_wedge_draws_the_will_hue_and_carries_a_distinct_verb_name() -> void:
	var menu := auto_free(SocialRadialMenu.new()) as SocialRadialMenu
	menu.owner_player = _player
	var params := _player.feedback_params
	var names: Array = []
	for verb: String in PlayerSocialAim.WEDGE_ANGLES:
		assert_bool(verb in VerbParams.VERB_IDS).is_true()
		assert_bool(names.has(verb)).is_false()
		names.append(verb)
	assert_int(names.size()).is_equal(4)
	TestSupport.assert_color(
		self, menu.wedge_color(true), UITokens.POOL_WILL, "an aimed wedge is the will hue"
	)
	assert_float(menu.wedge_color(true).a).is_equal_approx(1.0, 0.001)
	TestSupport.assert_color(
		self, menu.wedge_color(false), UITokens.POOL_WILL, "an unaimed wedge is the will hue"
	)
	assert_float(menu.wedge_color(false).a).is_equal_approx(params.social_wedge_dim_alpha, 0.001)


func test_social_menu_open_and_aimed_wedge_are_readable_headless() -> void:
	(
		assert_bool(_player.social_aim.is_menu_visible())
		. override_failure_message("a fresh player opens with the menu closed")
		. is_false()
	)
	assert_str(_player.social_aim.aimed_wedge()).is_equal("")


## The drawn menu owns no state of its own — it is a reading of the player's,
## which is what keeps it off the headless path entirely.
func test_the_drawn_menu_reads_its_state_off_the_player() -> void:
	var menu := auto_free(SocialRadialMenu.new()) as SocialRadialMenu
	menu.owner_player = _player
	add_child(menu)

	assert_bool(menu.is_visible_now()).is_false()

	_player.social_aim.menu_open = true
	_player.social_aim.update_aim(Vector2.DOWN)
	assert_bool(menu.is_visible_now()).is_true()
	assert_str(menu.aimed_wedge()).is_equal("deceive")
