extends GdUnitTestSuite

# The body pool's drawn bar (RFC 0015 B1, proposal D-POOLS): present on every
# actor, tracking its own pool independently of mana, stacked above HpBar, and
# filled in its own named colour (R6).


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func _bar_of(actor: Actor) -> BodyBar:
	return actor.get_node("BodyBar") as BodyBar


func test_a_body_bar_exists_on_the_player_the_enemy_and_the_npc() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	var enemy: EnemySquare = auto_free(TestSupport.make_enemy())
	var npc: NPCSquare = auto_free(TestSupport.make_npc())
	for actor: Actor in [player, enemy, npc]:
		add_child(actor)
		assert_object(_bar_of(actor)).is_instanceof(BodyBar)


func test_after_process_the_bar_reads_the_body_pool() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	player.body_component.spend(30.0)
	var bar := _bar_of(player)
	bar._process(0.0)
	assert_float(bar.value).is_equal_approx(player.body_component.percent() / 100.0, 0.001)


func test_both_bars_track_their_own_pool_independently() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	player.body_component.spend(30.0)
	_bar_of(player)._process(0.0)
	player._update_bars()
	assert_float(_bar_of(player).value).is_equal_approx(
		player.body_component.percent() / 100.0, 0.001
	)
	assert_float(player.get_node("ManaBar").value).is_equal_approx(1.0, 0.001)
	player.mana_component.spend(10.0)
	player._update_bars()
	assert_float(_bar_of(player).value).is_equal_approx(
		player.body_component.percent() / 100.0, 0.001
	)


func test_the_bar_has_an_outlined_track_and_a_fill() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	var track := _bar_of(player).get_theme_stylebox("background") as StyleBoxFlat
	assert_object(track).is_not_null()
	assert_int(track.border_width_left).is_equal(int(player.feedback_params.bar_outline_width_px))
	assert_object(_bar_of(player).get_theme_stylebox("fill")).is_not_null()


func test_the_body_bar_sits_two_pixels_above_hp_with_no_overlap() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	var bar := _bar_of(player)
	var hp: ProgressBar = player.get_node("HpBar")
	assert_float(hp.offset_top - bar.offset_bottom).is_equal_approx(2.0, 0.001)
	assert_float(bar.offset_bottom - bar.offset_top).is_equal_approx(4.0, 0.001)


## R6: the fill is a named constant, pinned distinct from every other bar's fill.
func test_the_fill_is_its_named_colour_and_differs_from_every_other_bar() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	_bar_of(player)._process(0.0)
	var fill := TestSupport.fill_color(player, "BodyBar")
	assert_bool(fill.is_equal_approx(BodyBar.FILL_COLOR)).is_true()
	assert_bool(BodyBar.FILL_COLOR.is_equal_approx(Color("d4ac0d"))).is_true()
	assert_bool(fill.is_equal_approx(TestSupport.fill_color(player, "HpBar"))).is_false()
	assert_bool(fill.is_equal_approx(TestSupport.fill_color(player, "ManaBar"))).is_false()
	var neutral: PlayerActor = auto_free(TestSupport.make_player("player:neutral"))
	neutral.disposition = 0.0
	add_child(neutral)
	neutral._update_bars()
	var will := TestSupport.fill_color(neutral, "WillBar")
	assert_bool(fill.is_equal_approx(will)).is_false()
	assert_bool(fill.is_equal_approx(Actor.WILL_BAR_FRIENDLY_COLOR)).is_false()
	assert_bool(fill.is_equal_approx(Actor.WILL_BAR_HOSTILE_COLOR)).is_false()


## RFC 0018 H4: the refusal flash lights the body bar's track in the body hue, only while body is
## the pool that was short. A mana-short flash leaves it alone, and the fill never flashes.
func test_the_refusal_flash_lights_the_body_track_only_for_a_body_short_flash() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	var bar := _bar_of(player)
	bar._process(0.0)
	TestSupport.assert_color(
		self,
		TestSupport.track_color(player, "BodyBar"),
		BodyBar.TRACK_COLOR,
		"the track is its own colour at rest"
	)

	player.hit_feedback_component.flash_mana_bar("mana")
	bar._process(0.0)
	TestSupport.assert_color(
		self,
		TestSupport.track_color(player, "BodyBar"),
		BodyBar.TRACK_COLOR,
		"a mana-short flash does not light the body track"
	)

	player.hit_feedback_component.flash_mana_bar("body")
	bar._process(0.0)
	TestSupport.assert_color(
		self,
		TestSupport.track_color(player, "BodyBar"),
		PoolReadout.hue(&"body"),
		"a body-short flash lights the body track in the body hue"
	)
	TestSupport.assert_color(
		self,
		TestSupport.fill_color(player, "BodyBar"),
		BodyBar.FILL_COLOR,
		"the fill never flashes"
	)

	player.hit_feedback_component._mana_flash_until_ms = Time.get_ticks_msec() - 1
	bar._process(0.0)
	TestSupport.assert_color(
		self,
		TestSupport.track_color(player, "BodyBar"),
		BodyBar.TRACK_COLOR,
		"the track goes back once the flash deadline passes"
	)
	TestSupport.assert_color(
		self, TestSupport.fill_color(player, "BodyBar"), BodyBar.FILL_COLOR, "fill is unchanged"
	)
