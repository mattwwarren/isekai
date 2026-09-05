extends GdUnitTestSuite

# Disposition and height are already replicated but were invisible: a hostile
# square and a friendly one drew identically, and a crouched or airborne one
# was indistinguishable from a standing one. These are the pure functions the
# per-frame redraw reads, so the mapping is asserted without a viewport.


func test_hostile_disposition_is_red() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	actor.disposition = -1.0
	assert_str(actor.disposition_kind()).is_equal("hostile")
	assert_that(actor.body_color()).is_equal(Actor.COLOR_HOSTILE)


func test_neutral_disposition_is_grey() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	actor.disposition = 0.0
	assert_str(actor.disposition_kind()).is_equal("neutral")
	assert_that(actor.body_color()).is_equal(Actor.COLOR_NEUTRAL)


func test_friendly_disposition_is_green() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	actor.disposition = 1.0
	assert_str(actor.disposition_kind()).is_equal("friendly")
	assert_that(actor.body_color()).is_equal(Actor.COLOR_FRIENDLY)


## The player is the one square whose colour is an identity, not a reading —
## it has to stay findable on screen no matter what a social verb does to its
## disposition.
func test_player_body_color_is_always_white_regardless_of_disposition() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	player.disposition = -1.0
	assert_that(player.body_color()).is_equal(PlayerActor.COLOR_PLAYER)


func test_airborne_offsets_the_body_up_by_4px() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	actor.height_layer = HeightLayer.AIRBORNE
	assert_float(actor.height_offset()).is_equal_approx(Actor.AIRBORNE_OFFSET_PX, 0.001)
	assert_float(actor.height_fill_multiplier()).is_equal_approx(1.0, 0.001)


func test_crouched_darkens_the_fill() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	actor.height_layer = HeightLayer.CROUCHED
	(
		assert_float(actor.height_fill_multiplier())
		. override_failure_message("a crouched square has to read as lower, not identical")
		. is_less(1.0)
	)
	assert_float(actor.height_offset()).is_equal_approx(0.0, 0.001)


func test_ground_height_is_unmodified() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	actor.height_layer = HeightLayer.GROUND
	assert_float(actor.height_offset()).is_equal_approx(0.0, 0.001)
	assert_float(actor.height_fill_multiplier()).is_equal_approx(1.0, 0.001)
