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


## Every other test in this suite calls body_color()/height_offset()/
## _update_bars() directly, so none of them would catch a broken or unwired
## `_process()` itself — the exact failure mode (visuals silently not applied)
## that shipped past a green suite before this ticket. This drives a real
## engine frame and asserts the Body/StaminaBar nodes actually changed.
func test_process_applies_body_visual_and_bars_on_a_real_frame() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	add_child(actor)
	var body: ColorRect = actor.get_node("Body")
	var rest_y := body.position.y

	actor.disposition = -1.0
	actor.height_layer = HeightLayer.AIRBORNE
	actor.stamina_component.spend(30.0)

	await get_tree().process_frame

	(
		assert_that(body.color)
		. override_failure_message("_process never applied body_color() to the Body node")
		. is_equal(actor.body_color())
	)
	(
		assert_float(body.position.y)
		. override_failure_message("_process never applied height_offset() to the Body node")
		. is_equal_approx(rest_y + Actor.AIRBORNE_OFFSET_PX, 0.001)
	)
	var bar: ProgressBar = actor.get_node("StaminaBar")
	(
		assert_float(bar.value)
		. override_failure_message("_process never applied stamina percent to the StaminaBar node")
		. is_equal_approx(actor.stamina_component.percent() / 100.0, 0.001)
	)
