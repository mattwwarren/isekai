extends GdUnitTestSuite

# Disposition and height are already replicated but were invisible: a hostile
# square and a friendly one drew identically, and a crouched or airborne one
# was indistinguishable from a standing one. These are the pure functions the
# per-frame redraw reads, so the mapping is asserted without a viewport.

## The operator's bar-geometry-and-colors resolution comment's literal hex
## values, kept apart from `Actor.*_COLOR` so a typo in the production constant
## fails this suite instead of grading itself against its own mistake.
const _HP_BAR_FILL_COLOR := Color("c0392b")
const _HP_BAR_TRACK_COLOR := Color("3a1f1f")
const _WILL_BAR_FILL_COLOR := Color("2e86de")
const _WILL_BAR_TRACK_COLOR := Color("1f2a3a")
const _WILL_BAR_FRIENDLY_COLOR := Color("27ae60")
const _WILL_BAR_HOSTILE_COLOR := Color("c0392b")
## P3's geometry, likewise spelled out here rather than read off
## `FeedbackParams` — a suite that sources its expectations from the resource
## under test would pass on any value that resource happened to hold.
const _BAR_WIDTH_PX := 26.0
const _BAR_HEIGHT_PX := 4.0
const _BAR_GAP_PX := 2.0
const _BAR_OUTLINE_WIDTH_PX := 1
const _BAR_OUTLINE_COLOR := Color("101014")
## Every bar that owns its own track. `HpBar` is the exception on purpose: it
## rides transparently on `HpBarGhost`, which is the one that draws the track
## and therefore the outline.
const _OUTLINED_BARS := ["StaminaBar", "WillBar", "HpBarGhost"]
## Enough headroom over a timed animation that a slow headless frame cannot
## fail the assertion that the animation has finished.
const _ANIMATION_SLACK_S := 0.1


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


## A 4px lift and a dimmer fill were the whole of the third axis, and playtest
## round 2 still could not tell an airborne square from a standing one at a
## glance. Scale is the reading that survives being small: a body that grew is
## closer to the camera, one that shrank is lower.
func test_airborne_scales_the_body_up_to_1_2() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	actor.height_layer = HeightLayer.AIRBORNE
	(
		assert_vector(actor.height_scale())
		. override_failure_message("an airborne square has to read as nearer, not merely higher")
		. is_equal_approx(Vector2.ONE * Actor.AIRBORNE_SCALE, Vector2.ONE * 0.001)
	)


func test_crouched_scales_the_body_down_to_0_8() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	actor.height_layer = HeightLayer.CROUCHED
	(
		assert_vector(actor.height_scale())
		. override_failure_message("a crouched square has to read as lower, not identical")
		. is_equal_approx(Vector2.ONE * Actor.CROUCH_SCALE, Vector2.ONE * 0.001)
	)


func test_ground_height_scale_is_unmodified() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	actor.height_layer = HeightLayer.GROUND
	assert_vector(actor.height_scale()).is_equal_approx(Vector2.ONE, Vector2.ONE * 0.001)


## The same gap `test_process_applies_body_visual_and_bars_on_a_real_frame`
## exists for: a pure query nothing ever applies is a visual that silently
## never ships, which is exactly what a green suite hid before that case landed.
func test_process_applies_height_scale_on_a_real_frame() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	add_child(actor)
	actor.set_physics_process(false)
	var body: ColorRect = actor.get_node("VisualOffset/Body")
	actor.height_layer = HeightLayer.AIRBORNE

	await get_tree().process_frame

	(
		assert_vector(body.scale)
		. override_failure_message("_process never applied height_scale() to the Body node")
		. is_equal_approx(actor.height_scale(), Vector2.ONE * 0.001)
	)


## The case that would fail if `EnemySquare._update_body_visual()` clobbered the
## base scale instead of composing it: a crouched square mid-tell owes the
## viewer both readings at once, and either one written alone is a lie about the
## other. `Vector2 * Vector2` is component-wise in Godot, which is what makes one
## write carry both.
func test_enemy_squash_and_height_scale_compose() -> void:
	var enemy := auto_free(TestSupport.make_enemy()) as EnemySquare
	add_child(enemy)
	# The state machine is driven by `_physics_process`; switching it off holds
	# the square mid-tell rather than letting the telegraph resolve out from
	# under the assertion.
	enemy.set_physics_process(false)
	enemy.begin_telegraph(0, null)
	enemy.height_layer = HeightLayer.CROUCHED
	var body: ColorRect = enemy.get_node("VisualOffset/Body")

	await get_tree().process_frame

	(
		assert_vector(enemy.squash_scale())
		. override_failure_message("this case needs a square that is actually mid-tell")
		. is_equal_approx(enemy.feedback_params.windup_squash_scale, Vector2.ONE * 0.001)
	)
	(
		assert_vector(body.scale)
		. override_failure_message("the wind-up squash and the crouch have to compose, not replace")
		. is_equal_approx(enemy.squash_scale() * enemy.height_scale(), Vector2.ONE * 0.001)
	)


## Every other test in this suite calls body_color()/height_offset()/
## _update_bars() directly, so none of them would catch a broken or unwired
## `_process()` itself — the exact failure mode (visuals silently not applied)
## that shipped past a green suite before this ticket. This drives a real
## engine frame and asserts the Body/StaminaBar nodes actually changed.
func test_process_applies_body_visual_and_bars_on_a_real_frame() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	add_child(actor)
	# Body hangs under VisualOffset since #55 — knockback and the will-hit shiver
	# displace that wrapper, leaving the bars above it fixed.
	var body: ColorRect = actor.get_node("VisualOffset/Body")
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


## HP no longer lands on the bar the frame it changes — it animates down over
## `hp_fill_shrink_ms` — so this waits the animation out rather than asserting
## against a bar that is still on its way there.
func test_process_applies_hp_and_will_bars_on_a_real_frame() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	add_child(actor)
	actor.hp = 40.0
	actor.will = 25.0

	await _settled_hp(actor)

	(
		assert_float((actor.get_node("HpBar") as ProgressBar).value)
		. override_failure_message("_process never applied hp percent to the HpBar node")
		. is_equal_approx(actor.hp_percent() / 100.0, 0.01)
	)
	(
		assert_float((actor.get_node("WillBar") as ProgressBar).value)
		. override_failure_message("_process never applied will percent to the WillBar node")
		. is_equal_approx(actor.will_percent() / 100.0, 0.001)
	)


## Bottom to top: stamina, will, HP. The pool you spend sits nearest the body;
## the two numbers that decide whether the square is still in the fight sit
## above it. The enemy's telegraph bar keeps its own place under all three.
func test_bar_stack_order_is_hp_above_will_above_stamina() -> void:
	for body: Actor in [TestSupport.make_player(), TestSupport.make_enemy()]:
		var actor: Actor = auto_free(body)
		add_child(actor)
		var hp_y := _bar_top(actor, "HpBar")
		var will_y := _bar_top(actor, "WillBar")
		var stamina_y := _bar_top(actor, "StaminaBar")
		(
			assert_float(hp_y)
			. override_failure_message("%s: HP has to sit above will" % actor.name)
			. is_less(will_y)
		)
		(
			assert_float(will_y)
			. override_failure_message("%s: will has to sit above stamina" % actor.name)
			. is_less(stamina_y)
		)


## Relative ordering alone would still pass a bar shrunk back to 3px or a gap
## reopened to 4px. Playtest round 1 read all three as unreadable slivers, so
## all three — stamina included, which the earlier pass exempted — are pinned to
## the ticket's 26x4px with 2px of clear air between them. The enemy's
## `TelegraphBar` keeps its own size: the pose replaced it as the read.
func test_every_bar_is_26x4px_with_a_2px_gap_above_its_neighbor() -> void:
	for body: Actor in [TestSupport.make_player(), TestSupport.make_enemy()]:
		var actor: Actor = auto_free(body)
		add_child(actor)
		var stamina := actor.get_node("StaminaBar") as Control
		var will := actor.get_node("WillBar") as Control
		var hp := actor.get_node("HpBar") as Control
		for bar: Control in [stamina, will, hp, actor.get_node("HpBarGhost") as Control]:
			_assert_bar_geometry(bar, actor.name)
		(
			assert_float(stamina.offset_top - will.offset_bottom)
			. override_failure_message("%s: will should sit 2px above stamina" % actor.name)
			. is_equal_approx(_BAR_GAP_PX, 0.001)
		)
		(
			assert_float(will.offset_top - hp.offset_bottom)
			. override_failure_message("%s: hp should sit 2px above will" % actor.name)
			. is_equal_approx(_BAR_GAP_PX, 0.001)
		)


## The ghost is the same rect as the fill it trails, or the segment between them
## would read as a bar of its own rather than as HP on its way down.
func test_the_hp_ghost_shares_the_hp_bars_rect() -> void:
	for body: Actor in [TestSupport.make_player(), TestSupport.make_enemy()]:
		var actor: Actor = auto_free(body)
		add_child(actor)
		var hp := actor.get_node("HpBar") as Control
		var ghost := actor.get_node("HpBarGhost") as Control
		(
			assert_vector(ghost.position)
			. override_failure_message("%s: the ghost drifted off the HP bar" % actor.name)
			. is_equal_approx(hp.position, Vector2.ONE * 0.001)
		)
		assert_vector(ghost.size).is_equal_approx(hp.size, Vector2.ONE * 0.001)


func test_bars_have_a_1px_outline_in_the_spec_color() -> void:
	for body: Actor in [TestSupport.make_player(), TestSupport.make_enemy()]:
		var actor: Actor = auto_free(body)
		add_child(actor)
		for bar_name: String in _OUTLINED_BARS:
			var box := _background_box(actor, bar_name)
			var where := "%s: %s" % [actor.name, bar_name]
			(
				assert_int(box.border_width_top)
				. override_failure_message(
					"%s needs a 1px outline to read against the arena" % where
				)
				. is_equal(_BAR_OUTLINE_WIDTH_PX)
			)
			assert_int(box.border_width_left).is_equal(_BAR_OUTLINE_WIDTH_PX)
			assert_int(box.border_width_right).is_equal(_BAR_OUTLINE_WIDTH_PX)
			assert_int(box.border_width_bottom).is_equal(_BAR_OUTLINE_WIDTH_PX)
			TestSupport.assert_color(
				self, box.border_color, _BAR_OUTLINE_COLOR, "%s outline is #101014" % where
			)


## Two opaque tracks stacked would hide the ghost segment entirely, which is the
## whole thing the pair exists to show.
func test_the_hp_bar_rides_transparently_on_its_own_ghost() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	add_child(actor)
	(
		assert_float(_background_box(actor, "HpBar").bg_color.a)
		. override_failure_message("an opaque HP track would paint over the ghost behind it")
		. is_equal_approx(0.0, 0.001)
	)


func _assert_bar_geometry(bar: Control, actor_name: String) -> void:
	(
		assert_float(bar.offset_right - bar.offset_left)
		. override_failure_message("%s: %s should be 26px wide" % [actor_name, bar.name])
		. is_equal_approx(_BAR_WIDTH_PX, 0.001)
	)
	(
		assert_float(bar.offset_bottom - bar.offset_top)
		. override_failure_message("%s: %s should be 4px tall" % [actor_name, bar.name])
		. is_equal_approx(_BAR_HEIGHT_PX, 0.001)
	)


func test_bar_base_colors_match_the_spec() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	add_child(actor)
	actor.disposition = 0.0

	await get_tree().process_frame

	TestSupport.assert_color(
		self, TestSupport.fill_color(actor, "HpBar"), _HP_BAR_FILL_COLOR, "HP fill is #C0392B"
	)
	# The ghost owns the track now, so that is where the HP track colour lives.
	TestSupport.assert_color(
		self,
		TestSupport.track_color(actor, "HpBarGhost"),
		_HP_BAR_TRACK_COLOR,
		"HP track is #3A1F1F"
	)
	TestSupport.assert_color(
		self,
		TestSupport.track_color(actor, "WillBar"),
		_WILL_BAR_TRACK_COLOR,
		"will track is #1F2A3A"
	)
	TestSupport.assert_color(
		self,
		TestSupport.fill_color(actor, "WillBar"),
		_WILL_BAR_FILL_COLOR,
		"a neutral square's will bar is the untinted base blue"
	)


## Disposition already reads as a colour on the body; on the will bar it is the
## same reading again, so a square you have half talked round looks half talked
## round while you are still working on its will.
func test_will_bar_tints_by_disposition_band() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	add_child(actor)

	actor.disposition = 1.0
	await get_tree().process_frame
	TestSupport.assert_color(
		self,
		TestSupport.fill_color(actor, "WillBar"),
		_WILL_BAR_FRIENDLY_COLOR,
		"a fully friendly square's will bar reads green"
	)

	actor.disposition = -1.0
	await get_tree().process_frame
	TestSupport.assert_color(
		self,
		TestSupport.fill_color(actor, "WillBar"),
		_WILL_BAR_HOSTILE_COLOR,
		"a fully hostile square's will bar reads red"
	)


## Playtest round 1 could not tell a half-talked-round square from a neutral one
## at a glance, so the tint reaches full saturation at half the disposition it
## used to need.
func test_will_tint_saturation_is_doubled() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	add_child(actor)

	actor.disposition = 0.5
	await get_tree().process_frame
	TestSupport.assert_color(
		self,
		TestSupport.fill_color(actor, "WillBar"),
		_WILL_BAR_FRIENDLY_COLOR,
		"half friendly should already read fully green"
	)

	actor.disposition = -0.5
	await get_tree().process_frame
	TestSupport.assert_color(
		self,
		TestSupport.fill_color(actor, "WillBar"),
		_WILL_BAR_HOSTILE_COLOR,
		"half hostile should already read fully red"
	)


## A hit that only moved a number is not a hit you felt. The fill drops over
## `hp_fill_shrink_ms` and a paler ghost trails behind it for
## `hp_ghost_catchup_ms`, so how much was taken is legible after the fact.
func test_hp_loss_animates_the_fill_and_the_ghost_catches_up() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	add_child(actor)
	await get_tree().process_frame
	var hp_bar := actor.get_node("HpBar") as ProgressBar
	var ghost := actor.get_node("HpBarGhost") as ProgressBar

	actor.take_damage(50.0)
	await get_tree().process_frame
	(
		assert_float(hp_bar.value)
		. override_failure_message("the fill snapped to the new HP instead of animating down")
		. is_greater(0.8)
	)

	await get_tree().create_timer(_shrink_s(actor)).timeout
	(
		assert_float(hp_bar.value)
		. override_failure_message("the fill never arrived at the HP it was animating toward")
		. is_equal_approx(0.5, 0.02)
	)
	(
		assert_float(ghost.value)
		. override_failure_message("the ghost should still be trailing above the fill")
		. is_greater(hp_bar.value)
	)

	await get_tree().create_timer(_catchup_s(actor)).timeout
	(
		assert_float(ghost.value)
		. override_failure_message("the ghost never caught up to the fill")
		. is_equal_approx(hp_bar.value, 0.02)
	)


## Long enough for both the fill and the ghost to have finished, so a caller
## that only wants the settled number does not have to know either duration.
func _settled_hp(actor: Actor) -> void:
	await get_tree().create_timer(_catchup_s(actor)).timeout


func _shrink_s(actor: Actor) -> float:
	return actor.feedback_params.hp_fill_shrink_ms / 1000.0 + _ANIMATION_SLACK_S


func _catchup_s(actor: Actor) -> float:
	return actor.feedback_params.hp_ghost_catchup_ms / 1000.0 + _ANIMATION_SLACK_S


func _bar_top(actor: Actor, bar: String) -> float:
	return (actor.get_node(bar) as Control).position.y


## The whole stylebox rather than one colour off it, because the outline test
## asserts on border widths too. Colour-only lookups go through `TestSupport`.
func _background_box(actor: Actor, bar: String) -> StyleBoxFlat:
	return (actor.get_node(bar) as ProgressBar).get_theme_stylebox("background") as StyleBoxFlat
